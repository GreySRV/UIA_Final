"""Role x endpoint matrix: expected HTTP status for every combination."""
import hashlib
import json

import pytest
from fastapi.testclient import TestClient

TOKENS = {"admin": "t-admin", "editor": "t-editor", "viewer": "t-viewer"}
NOTE = {"title": "title", "body": "body"}

# (who, method, path, expected status); who=None means no Authorization header
CASES = [
    (None,     "GET",    "/notes",   401),
    ("wrong",  "GET",    "/notes",   401),
    ("viewer", "GET",    "/notes",   200),
    ("viewer", "GET",    "/notes/1", 200),
    ("viewer", "POST",   "/notes",   403),
    ("viewer", "PUT",    "/notes/1", 403),
    ("viewer", "DELETE", "/notes/1", 403),
    ("editor", "GET",    "/notes",   200),
    ("editor", "POST",   "/notes",   201),
    ("editor", "PUT",    "/notes/1", 200),
    ("editor", "DELETE", "/notes/1", 403),
    ("admin",  "GET",    "/notes",   200),
    ("admin",  "POST",   "/notes",   201),
    ("admin",  "PUT",    "/notes/1", 200),
    ("admin",  "DELETE", "/notes/1", 204),
]


def headers_for(who):
    if who is None:
        return {}
    return {"Authorization": f"Bearer {TOKENS.get(who, who)}"}


@pytest.fixture
def client(tmp_path, monkeypatch):
    tokens_file = tmp_path / "tokens.json"
    tokens_file.write_text(json.dumps({"tokens": [
        {"name": role, "role": role,
         "sha256": hashlib.sha256(tok.encode()).hexdigest()}
        for role, tok in TOKENS.items()
    ]}))
    monkeypatch.setenv("NOTESAPI_TOKENS_FILE", str(tokens_file))
    monkeypatch.setenv("NOTESAPI_DB", str(tmp_path / "notes.db"))
    from app.main import app
    with TestClient(app) as c:
        # seed note with id=1
        r = c.post("/notes", json=NOTE, headers=headers_for("admin"))
        assert r.status_code == 201
        yield c


@pytest.mark.parametrize("who,method,path,expected", CASES)
def test_matrix(client, who, method, path, expected):
    body = NOTE if method in ("POST", "PUT") else None
    r = client.request(method, path, headers=headers_for(who), json=body)
    assert r.status_code == expected


def test_health_is_public(client):
    assert client.get("/health").status_code == 200


def test_missing_note_is_404(client):
    r = client.get("/notes/999", headers=headers_for("viewer"))
    assert r.status_code == 404


def test_invalid_body_is_422(client):
    r = client.post("/notes", json={"title": ""}, headers=headers_for("editor"))
    assert r.status_code == 422


def test_401_has_www_authenticate(client):
    r = client.get("/notes")
    assert r.headers["www-authenticate"] == "Bearer"
