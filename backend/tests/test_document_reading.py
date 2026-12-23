import zipfile

import pytest

from app.services import file_service
from app.services.indexer_service import IndexerService
from app.services.security_pipeline import SecurityPipeline
from test_rag_and_deepeval import _OfflineHashEmbeddingFunction


def _build_minimal_pdf(text: str) -> bytes:
    """Construct a valid minimal 1-page PDF containing extractable Helvetica text."""
    escaped = text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")
    stream = f"BT /F1 12 Tf 72 720 Td ({escaped}) Tj ET".encode("latin-1")
    objs = [
        b"1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n",
        b"2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj\n",
        b"3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >> endobj\n",
        b"4 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj\n",
        f"5 0 obj << /Length {len(stream)} >> stream\n".encode("ascii") + stream + b"\nendstream endobj\n",
    ]
    out = bytearray(b"%PDF-1.4\n")
    offsets = [0]
    for obj in objs:
        offsets.append(len(out))
        out.extend(obj)
    xref_pos = len(out)
    out.extend(f"xref\n0 {len(offsets)}\n".encode("ascii"))
    out.extend(b"0000000000 65535 f \n")
    for off in offsets[1:]:
        out.extend(f"{off:010d} 00000 n \n".encode("ascii"))
    out.extend(
        f"trailer << /Size {len(offsets)} /Root 1 0 R >>\nstartxref\n{xref_pos}\n%%EOF\n".encode("ascii")
    )
    return bytes(out)


@pytest.mark.asyncio
async def test_read_pdf_extracts_text_not_raw_binary(tmp_path):
    pdf_path = tmp_path / "sample.pdf"
    pdf_path.write_bytes(_build_minimal_pdf("Hello Jinnling PDF Reader"))

    content = await file_service.read_file_content(str(pdf_path))
    assert "Hello Jinnling PDF Reader" in content
    assert "%PDF-1.4" not in content


@pytest.mark.asyncio
async def test_read_docx_extracts_paragraphs_and_tables(tmp_path):
    docx_path = tmp_path / "sample.docx"
    doc_xml = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        "<w:body>"
        "<w:p><w:r><w:t>Project Summary</w:t></w:r></w:p>"
        "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>Budget: 100</w:t></w:r></w:p></w:tc></w:tr></w:tbl>"
        "</w:body></w:document>"
    )
    with zipfile.ZipFile(docx_path, "w") as zf:
        zf.writestr("word/document.xml", doc_xml)

    content = await file_service.read_file_content(str(docx_path))
    assert "Project Summary" in content
    assert "Budget: 100" in content
    assert "PK\x03\x04" not in content


def test_pdf_security_allows_benign_bytes_blocks_real_js(tmp_path):
    # Benign PDF containing literal "/AA" inside text stream must NOT be quarantined
    benign_pdf = tmp_path / "benign.pdf"
    benign_pdf.write_bytes(_build_minimal_pdf("Code /AA/BB ratio test"))
    ok, reason = SecurityPipeline.scan_document_active_content(str(benign_pdf))
    assert ok is True, reason

    # Malicious PDF containing /JavaScript dictionary action MUST be blocked
    evil_pdf = tmp_path / "evil.pdf"
    evil_pdf.write_bytes(b"%PDF-1.4\n1 0 obj << /OpenAction << /S /JavaScript /JS (app.alert(1)) >> >> endobj\n")
    ok_evil, reason_evil = SecurityPipeline.scan_document_active_content(str(evil_pdf))
    assert ok_evil is False
    assert "/JavaScript" in reason_evil

    # Binary malware regex skips false positives like "/bin/sh" in PDF docs
    ok_mal, _, _ = SecurityPipeline.scan_malware(str(benign_pdf))
    assert ok_mal is True


@pytest.mark.asyncio
async def test_search_file_context_isolated_to_user_and_file(tmp_path):
    chromadb = pytest.importorskip("chromadb")
    client = chromadb.PersistentClient(path=str(tmp_path / "doc_rag"))
    col = client.get_or_create_collection(
        name="doc_rag_col",
        embedding_function=_OfflineHashEmbeddingFunction(),
    )

    svc = IndexerService.__new__(IndexerService)
    svc.client = client
    svc.collection = col

    col.upsert(
        documents=["alpha invoice due friday", "beta other file", "bob private invoice"],
        metadatas=[
            {"scope": "user_file", "user_id": "alice", "file_id": "f1", "path": "f1.pdf"},
            {"scope": "user_file", "user_id": "alice", "file_id": "f2", "path": "f2.pdf"},
            {"scope": "user_file", "user_id": "bob", "file_id": "f1", "path": "bob.pdf"},
        ],
        ids=["a1", "a2", "b1"],
    )

    res = await svc.search_file_context("invoice due", user_id="alice", file_id="f1", limit=5)
    joined = " ".join(r["content"] for r in res)
    assert "alpha invoice due friday" in joined
    assert "beta other file" not in joined
    assert "bob private invoice" not in joined
