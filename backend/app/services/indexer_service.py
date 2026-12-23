import os
import asyncio
import logging
from typing import List, Dict, Any
try:
    import chromadb
    from chromadb.utils import embedding_functions
except ImportError:
    chromadb = None

try:
    from pypdf import PdfReader
    import pytesseract
    from PIL import Image
except ImportError:
    PdfReader = None
    pytesseract = None
    Image = None

from app.config import get_settings
from app.services.chroma_client import get_chroma_client

logger = logging.getLogger(__name__)

class IndexerService:
    def __init__(self):
        self.settings = get_settings()
        self.workspace_root = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
        self.db_path = os.path.join(self.settings.ARTIFACTS_PATH, "chroma_db")
        self.client = None
        self.collection = None

        if chromadb:
            try:
                self.client = get_chroma_client()
                if self.client is None:
                    return
                # Using a default lightweight embedding function
                self.ef = embedding_functions.DefaultEmbeddingFunction()
                self.collection = self.client.get_or_create_collection(
                    name="workspace_index",
                    embedding_function=self.ef
                )
            except Exception as e:
                logger.error(f"❌ Failed to initialize ChromaDB workspace_index: {e}")

    async def index_workspace(self):
        """Recursively scans and indexes the workspace."""
        if not self.collection:
            return {"status": "error", "message": "ChromaDB not initialized"}

        logger.info("🔍 Starting workspace indexing...")
        
        count = 0
        def _collect_paths():
            found = []
            for root, dirs, files in os.walk(self.workspace_root):
                dirs[:] = [d for d in dirs if not d.startswith('.') and d not in ['node_modules', 'build', '__pycache__', 'ios', 'android']]
                for file in files:
                    if file.endswith(('.dart', '.py', '.js', '.ts', '.html', '.css', '.md', '.pdf', '.docx', '.png', '.jpg', '.jpeg')):
                        found.append((file, os.path.join(root, file)))
            return found

        for file, file_path in await asyncio.to_thread(_collect_paths):
            rel_path = os.path.relpath(file_path, self.workspace_root)
            try:
                from app.services import file_service
                content = ""
                if file.endswith(('.dart', '.py', '.js', '.ts', '.html', '.css', '.md', '.pdf', '.docx')):
                    content = await file_service.read_file_content(file_path)
                # Image Files (OCR)
                elif file.endswith(('.png', '.jpg', '.jpeg')) and pytesseract and Image:
                    content = await asyncio.to_thread(self._extract_image_text, file_path)
                    
                if not content.strip():
                    continue
                    
                # Split large files into chunks
                chunks = self._chunk_text(content)
                
                for i, chunk in enumerate(chunks):
                    chunk_id = f"{rel_path}_chunk_{i}"
                    await asyncio.to_thread(
                        self.collection.upsert,
                        documents=[chunk],
                        metadatas=[{"scope": "workspace", "path": rel_path, "chunk": i}],
                        ids=[chunk_id]
                    )
                count += 1
            except Exception as e:
                logger.warning(f"⚠️ Failed to index {rel_path}: {e}")

        logger.info(f"✅ Indexed {count} files in workspace.")
        return {"status": "success", "files_indexed": count}

    async def index_single_file(self, file_path: str, user_id: str, file_id: str, task_id: str = None):
        """Indexes a single uploaded file asynchronously and reports progress to TaskEngine."""
        from app.services.task_engine import task_engine, TaskState
        import asyncio
        
        if not self.collection:
            logger.error("ChromaDB not initialized, skipping semantic indexing.")
            if task_id:
                await task_engine.update_task_state(task_id, TaskState.FAILED, "Vector database unavailable.")
            return

        if task_id:
            await task_engine.update_task_state(task_id, TaskState.INDEXING, "Extracting text content...", 0.2)

        rel_path = os.path.basename(file_path)
        content = ""
        
        try:
            # Simulate slight delay to avoid blocking event loop completely
            await asyncio.sleep(0.1)
            
            # Extract readable text via shared file_service (handles text/code, PDF, DOCX, OCR)
            from app.services import file_service
            if file_path.lower().endswith((
                '.dart', '.py', '.js', '.ts', '.html', '.css', '.md', '.txt',
                '.json', '.yaml', '.yml', '.cpp', '.c', '.java', '.go', '.rs',
                '.pdf', '.docx', '.csv', '.xml', '.sql', '.log',
            )):
                content = await file_service.read_file_content(file_path)
            # Image Files
            elif file_path.lower().endswith(('.png', '.jpg', '.jpeg')) and pytesseract and Image:
                content = await asyncio.to_thread(self._extract_image_text, file_path)

            if not content.strip():
                if task_id:
                    await task_engine.update_task_state(task_id, TaskState.COMPLETED, "File processed (No text found).", 1.0)
                return

            if task_id:
                await task_engine.update_task_state(task_id, TaskState.INDEXING, f"Chunking document ({len(content)} chars)...", 0.5)

            chunks = self._chunk_text(content, size=2000)
            
            if task_id:
                await task_engine.update_task_state(task_id, TaskState.INDEXING, f"Generating {len(chunks)} embeddings...", 0.7)

            for i, chunk in enumerate(chunks):
                chunk_id = f"user_{user_id}_file_{file_id}_chunk_{i}"
                await asyncio.to_thread(
                    self.collection.upsert,
                    documents=[chunk],
                    metadatas=[{"scope": "user_file", "user_id": user_id, "file_id": file_id, "path": rel_path, "chunk": i}],
                    ids=[chunk_id]
                )
                await asyncio.sleep(0.01) # Yield to event loop
            
            logger.info(f"✅ Indexed {len(chunks)} chunks for {rel_path}.")
            if task_id:
                await task_engine.update_task_state(task_id, TaskState.COMPLETED, "Vector indexing completed successfully.", 1.0)
                
        except Exception as e:
            logger.error(f"Failed to index single file {file_path}: {e}")
            if task_id:
                await task_engine.update_task_state(task_id, TaskState.FAILED, f"Extraction failed: {str(e)}")

    def _chunk_text(self, text: str, size: int = 1000) -> List[str]:
        """Simple sliding window chunking."""
        return [text[i:i+size] for i in range(0, len(text), size)]

    def _extract_pdf_text(self, file_path: str) -> str:
        """Extracts text from a PDF file using pypdf."""
        text = ""
        try:
            with open(file_path, 'rb') as f:
                reader = PdfReader(f)
                for page in reader.pages:
                    text += (page.extract_text() or "") + "\n"
        except Exception as e:
            logger.error(f"PDF Extraction Error: {e}")
        return text

    def _extract_image_text(self, file_path: str) -> str:
        """Extracts text from an image using Tesseract OCR."""
        text = ""
        try:
            # On Windows, you might need to specify the tesseract_cmd path if it's not in PATH
            # pytesseract.pytesseract.tesseract_cmd = r'C:\Program Files\Tesseract-OCR\tesseract.exe'
            img = Image.open(file_path)
            text = pytesseract.image_to_string(img)
        except Exception as e:
            logger.error(f"OCR Extraction Error: {e}")
        return text

    async def search_context(
        self,
        query: str,
        limit: int = 5,
        user_id: str | None = None,
        include_workspace: bool = True,
    ) -> List[Dict[str, Any]]:
        """Searches for relevant code snippets scoped to the user (and optionally shared workspace)."""
        if not self.collection:
            return []

        try:
            if user_id and not include_workspace:
                where_filter = {"user_id": user_id}
            elif user_id:
                where_filter = {"$or": [{"scope": "workspace"}, {"user_id": user_id}]}
            else:
                where_filter = {"scope": "workspace"}
            results = await asyncio.to_thread(
                self.collection.query,
                query_texts=[query],
                n_results=limit,
                where=where_filter,
            )

            docs = (results.get("documents") or [[]])[0]
            metas = (results.get("metadatas") or [[]])[0]
            context = []
            for i, doc in enumerate(docs):
                metadata = metas[i] if i < len(metas) else {}
                source_path = metadata.get("path", "Unknown File")
                if "file_id" in metadata:
                    source_path = f"Uploaded File: {source_path}"

                context.append({
                    "content": doc,
                    "path": source_path
                })
            return context
        except Exception as e:
            logger.error(f"❌ Search Error: {e}")
            return []

    async def search_file_context(
        self,
        query: str,
        user_id: str,
        file_id: str,
        limit: int = 6,
    ) -> List[Dict[str, Any]]:
        """Retrieve relevant chunks strictly from one user-owned uploaded file."""
        if not self.collection or not query:
            return []
        try:
            results = await asyncio.to_thread(
                self.collection.query,
                query_texts=[query],
                n_results=limit,
                where={"$and": [{"user_id": user_id}, {"file_id": file_id}]},
            )
            docs = (results.get("documents") or [[]])[0]
            metas = (results.get("metadatas") or [[]])[0]
            return [
                {
                    "content": doc,
                    "path": (metas[i] if i < len(metas) else {}).get("path", file_id),
                }
                for i, doc in enumerate(docs)
                if doc
            ]
        except Exception as e:
            logger.warning(f"File-scoped search error for {file_id}: {e}")
            return []

    async def delete_file_vectors(self, user_id: str, file_id: str) -> None:
        """Delete indexed chunks for one uploaded file."""
        if not self.collection:
            return
        try:
            await asyncio.to_thread(
                self.collection.delete,
                where={"$and": [{"user_id": user_id}, {"file_id": file_id}]},
            )
        except Exception as e:
            logger.warning(f"Failed to delete file vectors for {file_id}: {e}")

    async def delete_user_file_vectors(self, user_id: str) -> None:
        """Delete all indexed file chunks belonging to a user."""
        if not self.collection:
            return
        try:
            await asyncio.to_thread(
                self.collection.delete,
                where={"user_id": user_id},
            )
        except Exception as e:
            logger.warning(f"Failed to delete user file vectors for {user_id}: {e}")

# Singleton instance
indexer = IndexerService()
