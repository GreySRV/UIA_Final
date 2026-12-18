#!/usr/bin/env python3
"""Create a tokens file (hashes only) and print the plaintext tokens once.

Usage: python tools/make_tokens.py <output.json>

The file is created with mode 0600 and the script refuses to overwrite an
existing file. Plaintext tokens are shown only on stdout; store them safely.
"""
import hashlib
import json
import os
import secrets
import sys

USERS = [("alice", "admin"), ("bob", "editor"), ("carol", "viewer")]


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit("usage: make_tokens.py <output.json>")
    out = sys.argv[1]
    entries, lines = [], []
    for name, role in USERS:
        token = secrets.token_urlsafe(32)
        entries.append(
            {"name": name, "role": role,
             "sha256": hashlib.sha256(token.encode("utf-8")).hexdigest()}
        )
        lines.append(f"{role:7} {name:6} {token}")
    fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump({"tokens": entries}, f, indent=2)
        f.write("\n")
    print(f"written: {out}")
    print("\n".join(lines))


if __name__ == "__main__":
    main()
