import asyncio
import os
from defusedxml import ElementTree as ET
import zipfile
import aiofiles
from uuid import uuid4
from fastapi import UploadFile
from app.config import get_settings

settings = get_settings()
UPLOAD_DIR = settings.UPLOAD_PATH
MAX_UPLOAD_SIZE = 15 * 1024 * 1024
BLOCKED_EXTENSIONS = {'.exe', '.bat', '.sh', '.cmd', '.msi', '.dll', '.so', '.dylib', '.elf', '.bin', '.com', '.vbs'}

async def save_upload(user_id: str, file: UploadFile) -> str:
    """Save an uploaded file to local storage. Returns relative path."""
    # SECURITY FIX: Sanitize user_id to prevent path traversal attacks
    safe_user_id = "".join([c for c in user_id if c.isalnum() or c in ('-', '_')])
    user_dir = os.path.join(UPLOAD_DIR, safe_user_id)
    os.makedirs(user_dir, exist_ok=True)
        
    # Generate unique filename to avoid collisions
    filename = file.filename or "upload"
    ext = os.path.splitext(filename)[1].lower()
    if ext in BLOCKED_EXTENSIONS:
        raise ValueError(f"Uploading file type '{ext}' is not allowed.")
    safe_name = f"{uuid4()}{ext}"
    file_path = os.path.join(user_dir, safe_name)
    
    total_size = 0
    async with aiofiles.open(file_path, 'wb') as out_file:
        while content := await file.read(1024 * 1024):
            total_size += len(content)
            if total_size > MAX_UPLOAD_SIZE:
                await out_file.close()
                if os.path.exists(file_path):
                    os.remove(file_path)
                raise ValueError("File exceeds the 15MB upload limit.")
            await out_file.write(content)
        
    return file_path

from app.services.ocr_service import OCRService

MAX_DOC_EXTRACTED_CHARS = 250_000


def _extract_pdf_text_sync(file_path: str, *, include_page_headers: bool = False) -> str:
    """Extract readable text from a PDF using pypdf (runs in a worker thread)."""
    from pypdf import PdfReader

    parts: list[str] = []
    total = 0
    reader = PdfReader(file_path)
    for page_num, page in enumerate(reader.pages, start=1):
        page_text = (page.extract_text() or "").strip()
        if not page_text:
            continue
        parts.append(f"[Page {page_num}]\n{page_text}" if include_page_headers else page_text)
        total += len(page_text)
        if total >= MAX_DOC_EXTRACTED_CHARS:
            break
    text = "\n\n".join(parts)
    if not text.strip():
        return "[PDF contains no extractable text — it may be scanned or image-only.]"
    return text[:MAX_DOC_EXTRACTED_CHARS]


def _extract_docx_text_sync(file_path: str) -> str:
    """Extract readable paragraph/table text from a .docx archive using stdlib XML."""
    w_ns = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
    parts: list[str] = []
    total = 0
    with zipfile.ZipFile(file_path, "r") as zf:
        if "word/document.xml" not in zf.namelist():
            return "[DOCX archive is missing word/document.xml.]"
        raw_xml = zf.read("word/document.xml")
    root = ET.fromstring(raw_xml)
    for para in root.iter(f"{w_ns}p"):
        runs = [t.text for t in para.iter(f"{w_ns}t") if t.text]
        line = "".join(runs).strip()
        if line:
            parts.append(line)
            total += len(line)
            if total >= MAX_DOC_EXTRACTED_CHARS:
                break
    text = "\n".join(parts)
    if not text.strip():
        return "[DOCX document contains no extractable text.]"
    return text[:MAX_DOC_EXTRACTED_CHARS]


def _extract_xlsx_text_sync(file_path: str) -> str:
    """Extract readable rows from an .xlsx workbook using stdlib zipfile + XML."""
    s_ns = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
    shared_strings: list[str] = []
    parts: list[str] = []
    total = 0

    with zipfile.ZipFile(file_path, "r") as zf:
        names = set(zf.namelist())
        if "xl/sharedStrings.xml" in names:
            ss_root = ET.fromstring(zf.read("xl/sharedStrings.xml"))
            for si in ss_root.iter(f"{s_ns}si"):
                shared_strings.append("".join(t.text or "" for t in si.iter(f"{s_ns}t")))

        sheet_names = sorted(
            n for n in names if n.startswith("xl/worksheets/sheet") and n.endswith(".xml")
        )
        if not sheet_names:
            return "[XLSX workbook contains no worksheets.]"

        for idx, sname in enumerate(sheet_names, start=1):
            ws_root = ET.fromstring(zf.read(sname))
            sheet_rows: list[str] = []
            for row in ws_root.iter(f"{s_ns}row"):
                cells: list[str] = []
                for c in row.iter(f"{s_ns}c"):
                    ctype = c.attrib.get("t")
                    if ctype == "inlineStr":
                        val = "".join(t.text or "" for t in c.iter(f"{s_ns}t"))
                    else:
                        v = c.find(f"{s_ns}v")
                        raw = v.text if v is not None and v.text is not None else ""
                        if ctype == "s" and raw.isdigit():
                            pos = int(raw)
                            val = shared_strings[pos] if pos < len(shared_strings) else raw
                        else:
                            val = raw
                    cells.append(val.strip())
                if any(cells):
                    line = "\t".join(cells)
                    sheet_rows.append(line)
                    total += len(line)
                    if total >= MAX_DOC_EXTRACTED_CHARS:
                        break
            if sheet_rows:
                parts.append(f"[Sheet {idx}]\n" + "\n".join(sheet_rows))
            if total >= MAX_DOC_EXTRACTED_CHARS:
                break

    text = "\n\n".join(parts)
    if not text.strip():
        return "[XLSX workbook contains no extractable cell values.]"
    return text[:MAX_DOC_EXTRACTED_CHARS]


async def read_file_content(file_path: str) -> str:
    """Read readable text from text/code files, PDFs, DOCX, XLSX, and images (OCR)."""
    if not os.path.exists(file_path):
        raise FileNotFoundError(f"File not found at {file_path}")

    ext = os.path.splitext(file_path)[1].lower()

    if ext == ".pdf":
        return await asyncio.to_thread(_extract_pdf_text_sync, file_path)

    if ext == ".docx":
        return await asyncio.to_thread(_extract_docx_text_sync, file_path)

    if ext == ".xlsx":
        return await asyncio.to_thread(_extract_xlsx_text_sync, file_path)

    # Check if it's an image
    if OCRService.is_image(file_path):
        async with aiofiles.open(file_path, 'rb') as f:
            content = await f.read()
        return await asyncio.to_thread(OCRService.extract_text, content)

    async with aiofiles.open(file_path, 'r', encoding='utf-8', errors='ignore') as f:
        return await f.read()

def get_language_from_ext(filename: str) -> str:
    """Infer language from file extension."""
    ext = os.path.splitext(filename)[1].lower()
    
    mapping = {
        # 🧠 Core Languages
        '.py': 'python',
        '.dart': 'dart',
        '.js': 'javascript',
        '.mjs': 'javascript',
        '.cjs': 'javascript',
        '.ts': 'typescript',
        '.java': 'java',
        '.kt': 'kotlin',
        '.kts': 'kotlin',
        '.swift': 'swift',
        '.go': 'go',
        '.rs': 'rust',
        '.rb': 'ruby',
        '.php': 'php',
        '.cs': 'csharp',

        # 💻 C / C++ Family
        '.c': 'c',
        '.h': 'c',
        '.cpp': 'cpp',
        '.cc': 'cpp',
        '.cxx': 'cpp',
        '.hpp': 'cpp',
        '.hh': 'cpp',

        # 🌐 Web
        '.html': 'html',
        '.htm': 'html',
        '.css': 'css',
        '.scss': 'scss',
        '.sass': 'sass',
        '.less': 'less',

        # 📦 Data / Config
        '.json': 'json',
        '.yaml': 'yaml',
        '.yml': 'yaml',
        '.xml': 'xml',
        '.toml': 'toml',
        '.ini': 'ini',
        '.env': 'env',

        # 🧮 Database
        '.sql': 'sql',
        '.psql': 'sql',
        '.sqlite': 'sql',

        # 🐚 Shell / Scripts
        '.sh': 'shell',
        '.bash': 'bash',
        '.zsh': 'zsh',
        '.fish': 'fish',

        # 📱 Mobile / Cross-platform
        '.gradle': 'gradle',
        '.groovy': 'groovy',

        # 🧠 Functional / Other
        '.scala': 'scala',
        '.clj': 'clojure',
        '.hs': 'haskell',
        '.elm': 'elm',
        '.erl': 'erlang',
        '.ex': 'elixir',
        '.exs': 'elixir',

        # 🧾 Markup / Docs
        '.md': 'markdown',
        '.markdown': 'markdown',
        '.tex': 'latex',
        '.rst': 'restructuredtext',
        '.pdf': 'pdf',
        '.docx': 'docx',
        '.xlsx': 'xlsx',
        '.csv': 'csv',

        # 🎮 / Low-level
        '.asm': 'assembly',
        '.s': 'assembly',

        # 🧩 Others
        '.lua': 'lua',
        '.pl': 'perl',
        '.pm': 'perl',
        '.r': 'r',
        '.mat': 'matlab',
        '.m': 'objective-c',

        # ⚙️ DevOps / Infra
        '.dockerfile': 'docker',
        '.tf': 'terraform',

        # 🔐 Misc
        '.bat': 'batch',
        '.ps1': 'powershell',

        # 📊 Data Science
        '.ipynb': 'jupyter',

        # 🧱 Frontend Frameworks
        '.vue': 'vue',
        '.svelte': 'svelte',

        # 🧬 Others (rare but useful)
        '.nim': 'nim',
        '.zig': 'zig',
        '.cr': 'crystal',
        '.v': 'vlang',
    }
    return mapping.get(ext, 'text')
