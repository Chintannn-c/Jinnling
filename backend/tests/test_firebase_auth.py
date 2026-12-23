"""Tests for POST /api/auth/firebase using mocked Firebase Admin verification."""

from unittest.mock import AsyncMock, patch

from test_auth_and_db import _FakeDB


def test_firebase_login_creates_user_and_issues_jwt(make_isolated_client):
    fake_db = _FakeDB()
    client = make_isolated_client(fake_db)

    mock_claims = {
        "uid": "fb_uid_123",
        "email": "Chintan@Example.com",
        "email_verified": True,
        "name": "Chintan",
        "picture": "https://example.com/avatar.png",
        "firebase": {"sign_in_provider": "google.com"},
    }
    with patch(
        "app.services.firebase_service.verify_firebase_id_token",
        new=AsyncMock(return_value=mock_claims),
    ):
        resp = client.post("/api/auth/firebase", json={"id_token": "fake-fb-id-token"})

    assert resp.status_code == 200
    body = resp.json()
    assert body["email"] == "chintan@example.com"
    assert body["full_name"] == "Chintan"
    assert body["picture_url"] == "https://example.com/avatar.png"
    assert body["access_token"]
    assert len(fake_db.user_sessions.docs) == 1


def test_firebase_login_rejects_unverified_email(make_isolated_client):
    fake_db = _FakeDB()
    client = make_isolated_client(fake_db)

    mock_claims = {
        "uid": "fb_uid_456",
        "email": "unverified@example.com",
        "email_verified": False,
        "firebase": {"sign_in_provider": "google.com"},
    }
    with patch(
        "app.services.firebase_service.verify_firebase_id_token",
        new=AsyncMock(return_value=mock_claims),
    ):
        resp = client.post("/api/auth/firebase", json={"id_token": "fake-fb-id-token"})

    assert resp.status_code == 400
    assert "unverified" in resp.json()["detail"].lower()


def test_firebase_login_rejects_invalid_token(make_isolated_client):
    fake_db = _FakeDB()
    client = make_isolated_client(fake_db)

    with patch(
        "app.services.firebase_service.verify_firebase_id_token",
        new=AsyncMock(side_effect=ValueError("Token expired")),
    ):
        resp = client.post("/api/auth/firebase", json={"id_token": "bad-token"})

    assert resp.status_code == 401
