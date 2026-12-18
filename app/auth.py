"""Static-token authentication and role-based access control (RBAC).

Tokens are never stored in plaintext: the tokens file holds only the SHA-256
hash of each token, together with a user name and a role. SHA-256 without a
salt is acceptable here because the tokens are long random strings
(secrets.token_urlsafe), not human-chosen passwords.

The tokens file is re-read on every request, so adding or removing a token
takes effect immediately, without restarting the service.
"""
import hashlib
import hmac
import json
import os
from dataclasses import dataclass

from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

# Higher rank = more privileges. A role may do everything lower roles can.
ROLE_RANK = {"viewer": 1, "editor": 2, "admin": 3}

bearer = HTTPBearer(auto_error=False)  # we raise 401 ourselves


@dataclass(frozen=True)
class Principal:
    name: str
    role: str


def tokens_path() -> str:
    return os.environ.get("NOTESAPI_TOKENS_FILE", "/etc/notesapi/tokens.json")


def load_tokens() -> list[dict]:
    with open(tokens_path(), encoding="utf-8") as f:
        return json.load(f)["tokens"]


def hash_token(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def _unauthorized() -> HTTPException:
    return HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Invalid or missing token",
        headers={"WWW-Authenticate": "Bearer"},
    )


def authenticate(
    creds: HTTPAuthorizationCredentials | None = Depends(bearer),
) -> Principal:
    """Return the caller's identity or raise 401."""
    if creds is None:
        raise _unauthorized()
    digest = hash_token(creds.credentials)
    match = None
    for entry in load_tokens():  # no early exit: constant work per request
        if hmac.compare_digest(digest, entry["sha256"]):
            match = entry
    if match is None:
        raise _unauthorized()
    return Principal(name=match["name"], role=match["role"])


def require_role(minimum: str):
    """Dependency factory: 401 if not authenticated, 403 if role is too low."""

    def dependency(principal: Principal = Depends(authenticate)) -> Principal:
        if ROLE_RANK[principal.role] < ROLE_RANK[minimum]:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Insufficient role",
            )
        return principal

    return dependency
