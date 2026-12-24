import pytest
from fastapi import HTTPException

from app.routes import approvals as approvals_route
from app.services.approval_gates import approval_gate_manager
from app.services.object_storage import ObjectStorageService, _safe_key


def test_object_storage_safe_key_blocks_traversal():
    assert _safe_key("/uploads/u1/file.txt") == "uploads/u1/file.txt"
    for bad in ("", "../secret", "u1/../u2/file", "a\x00b"):
        with pytest.raises(ValueError):
            _safe_key(bad)


@pytest.mark.asyncio
async def test_object_storage_local_fallback_crud(tmp_path):
    svc = ObjectStorageService(local_root=str(tmp_path))
    path = await svc.put_bytes("u1/hello.txt", b"world")
    assert path.endswith("hello.txt")
    assert await svc.get_bytes("u1/hello.txt") == b"world"
    assert await svc.delete_object("u1/hello.txt") is True
    with pytest.raises(FileNotFoundError):
        await svc.get_bytes("u1/hello.txt")


@pytest.mark.asyncio
async def test_object_storage_uses_s3_client_when_configured(monkeypatch):
    stored = {}

    class _FakeBody:
        def __init__(self, data):
            self._data = data

        def read(self):
            return self._data

    class _FakeS3:
        def put_object(self, Bucket, Key, Body, ContentType):
            stored[(Bucket, Key)] = (Body, ContentType)

        def get_object(self, Bucket, Key):
            return {"Body": _FakeBody(stored[(Bucket, Key)][0])}

        def delete_object(self, Bucket, Key):
            stored.pop((Bucket, Key), None)

    monkeypatch.setattr(
        "app.services.object_storage.get_settings",
        lambda: type(
            "S",
            (),
            {
                "S3_BUCKET": "jinnling-uploads",
                "S3_ENDPOINT_URL": "https://r2.example.com",
                "S3_ACCESS_KEY_ID": "test-key",
                "S3_SECRET_ACCESS_KEY": "test-secret",
                "S3_REGION": "auto",
                "UPLOAD_PATH": "data/uploads",
            },
        )(),
    )
    svc = ObjectStorageService()
    svc._s3_client = _FakeS3()
    uri = await svc.put_bytes("u1/doc.pdf", b"%PDF", content_type="application/pdf")
    assert uri == "s3://jinnling-uploads/u1/doc.pdf"
    assert await svc.get_bytes("u1/doc.pdf") == b"%PDF"
    assert await svc.delete_object("u1/doc.pdf") is True


@pytest.mark.asyncio
async def test_approvals_routes_enforce_owner_isolation():
    req = await approval_gate_manager.request_approval(
        action="write_file",
        agent="coder",
        description="Update main.py",
        affected_files=["main.py"],
        user_id="alice",
        metadata={"diff": "--- a/main.py\n+++ b/main.py\n-a\n+b"},
    )
    alice_pending = await approvals_route.list_pending_approvals(current_user_id="alice")
    bob_pending = await approvals_route.list_pending_approvals(current_user_id="bob")
    assert any(r["request_id"] == req.request_id for r in alice_pending["pending"])
    assert not any(r["request_id"] == req.request_id for r in bob_pending["pending"])

    with pytest.raises(HTTPException) as exc_info:
        await approvals_route.resolve_approval(req.request_id, approved=True, current_user_id="bob")
    assert exc_info.value.status_code == 404

    resolved = await approvals_route.resolve_approval(req.request_id, approved=True, current_user_id="alice")
    assert resolved["status"] == "resolved"
    assert resolved["approval"]["status"] == "approved"
