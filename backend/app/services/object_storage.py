"""Optional S3 / Cloudflare R2 object storage adapter with local-disk fallback."""

from __future__ import annotations

import asyncio
import logging
import os
from typing import Optional

from app.config import get_settings

logger = logging.getLogger(__name__)


def _safe_key(key: str) -> str:
    cleaned = str(key or "").replace("\\", "/").lstrip("/")
    if not cleaned or ".." in cleaned.split("/") or "\x00" in cleaned:
        raise ValueError("Invalid object storage key.")
    return cleaned


class ObjectStorageService:
    """Stores uploads in S3/R2 when configured, or local UPLOAD_PATH otherwise."""

    def __init__(self, *, local_root: Optional[str] = None):
        self._local_root = local_root
        self._s3_client = None

    @property
    def is_remote_enabled(self) -> bool:
        settings = get_settings()
        return bool((settings.S3_BUCKET or "").strip())

    def _get_local_root(self) -> str:
        return os.path.realpath(os.path.abspath(self._local_root or get_settings().UPLOAD_PATH))

    def _local_path(self, key: str) -> str:
        safe = _safe_key(key)
        root = self._get_local_root()
        target = os.path.realpath(os.path.abspath(os.path.join(root, *safe.split("/"))))
        if os.path.commonpath([os.path.normcase(root), os.path.normcase(target)]) != os.path.normcase(root):
            raise PermissionError("Object storage key escapes upload directory.")
        return target

    def _get_s3_client(self):
        if self._s3_client is not None:
            return self._s3_client
        import boto3  # Lazy optional dependency (only required when S3_BUCKET is set)

        settings = get_settings()
        kwargs = {
            "region_name": settings.S3_REGION or "us-east-1",
        }
        # Only pass static keys when explicitly set; on AWS ECS/EC2/App Runner
        # boto3 automatically uses the attached IAM Task / Instance Role.
        if settings.S3_ACCESS_KEY_ID and settings.S3_SECRET_ACCESS_KEY:
            kwargs["aws_access_key_id"] = settings.S3_ACCESS_KEY_ID
            kwargs["aws_secret_access_key"] = settings.S3_SECRET_ACCESS_KEY
        if settings.S3_ENDPOINT_URL:
            kwargs["endpoint_url"] = settings.S3_ENDPOINT_URL
        self._s3_client = boto3.client("s3", **kwargs)
        return self._s3_client

    async def put_bytes(
        self,
        key: str,
        data: bytes,
        *,
        content_type: str = "application/octet-stream",
    ) -> str:
        safe = _safe_key(key)
        if self.is_remote_enabled:
            settings = get_settings()
            client = self._get_s3_client()
            await asyncio.to_thread(
                client.put_object,
                Bucket=settings.S3_BUCKET,
                Key=safe,
                Body=data,
                ContentType=content_type,
            )
            return f"s3://{settings.S3_BUCKET}/{safe}"

        target = self._local_path(safe)

        def _write():
            os.makedirs(os.path.dirname(target), exist_ok=True)
            with open(target, "wb") as f:
                f.write(data)

        await asyncio.to_thread(_write)
        return target

    async def get_bytes(self, key: str) -> bytes:
        safe = _safe_key(key)
        if self.is_remote_enabled:
            settings = get_settings()
            client = self._get_s3_client()
            resp = await asyncio.to_thread(
                client.get_object,
                Bucket=settings.S3_BUCKET,
                Key=safe,
            )
            return await asyncio.to_thread(resp["Body"].read)

        target = self._local_path(safe)
        if not os.path.isfile(target):
            raise FileNotFoundError(f"Object not found: {safe}")

        def _read() -> bytes:
            with open(target, "rb") as f:
                return f.read()

        return await asyncio.to_thread(_read)

    async def put_file(
        self,
        key: str,
        file_path: str,
        *,
        content_type: str = "application/octet-stream",
    ) -> str:
        """Stream a local file to S3/R2 without loading the whole payload into RAM."""
        safe = _safe_key(key)
        if self.is_remote_enabled:
            settings = get_settings()
            client = self._get_s3_client()
            await asyncio.to_thread(
                client.upload_file,
                file_path,
                settings.S3_BUCKET,
                safe,
                ExtraArgs={"ContentType": content_type},
            )
            return f"s3://{settings.S3_BUCKET}/{safe}"
        return file_path

    async def delete_object(self, key: str) -> bool:
        safe = _safe_key(key)
        if self.is_remote_enabled:
            settings = get_settings()
            client = self._get_s3_client()
            await asyncio.to_thread(
                client.delete_object,
                Bucket=settings.S3_BUCKET,
                Key=safe,
            )
            return True

        target = self._local_path(safe)
        if os.path.isfile(target):
            await asyncio.to_thread(os.remove, target)
            return True
        return False


object_storage = ObjectStorageService()
