# Notes API — FastAPI + Nginx + static tokens (RBAC)

A small REST API for notes, protected by static bearer tokens with three roles,
served to the network only through an Nginx TLS reverse proxy and run as a
hardened systemd service on Linux.

Final project, *Unix-Based Internet Applications*, topic 13
(FastAPI + Nginx + Static Tokens, RBAC REST + proxy).

## Architecture

```
client ──HTTPS:443──▶ nginx ──HTTP 127.0.0.1:8000──▶ uvicorn/FastAPI ──▶ SQLite
        HTTP:80 ──301──▶ HTTPS      (TLS, rate limit,       (token auth, RBAC,
                                     size/time limits)       user "notesapi")
```

- **FastAPI** checks the `Authorization: Bearer <token>` header against a file of
  SHA-256 token hashes and enforces the role of the caller.
- **Nginx** terminates TLS (TLS 1.2/1.3), redirects HTTP to HTTPS, limits request
  rate (10 req/s per IP, burst 20, status 429), body size (64 KB) and timeouts.
- **uvicorn** listens on `127.0.0.1:8000` only; the firewall additionally allows
  inbound 22, 80 and 443 only.

### Roles

| Role     | GET /notes, /notes/{id} | POST, PUT | DELETE |
|----------|:-----------------------:|:---------:|:------:|
| `viewer` | yes                     | no (403)  | no (403) |
| `editor` | yes                     | yes       | no (403) |
| `admin`  | yes                     | yes       | yes    |

No token or an invalid token → `401`. Valid token with an insufficient role → `403`.
`GET /health` is public.

## Tested environment

Ubuntu 26.04 (`resolute`), Python 3.14.4, nginx 1.28.3, dependency versions
pinned in `requirements.lock`.

## Deployment on a clean Ubuntu/Debian host

Requirements: `git`, `sudo`, outbound internet access (apt and PyPI).

```bash
git clone https://github.com/GreySRV/UIA_Final.git notesapi
cd notesapi
sudo bash deploy/install.sh
```

The script installs packages (nginx, python3-venv, ufw, openssl, curl), creates the
`notesapi` system user (no shell, no home), installs the code into `/opt/notesapi`
(owned by root) with a virtualenv built from `requirements.lock`, generates tokens
and a private CA with a server certificate, installs the nginx configuration and the
systemd unit, enables the firewall and runs a smoke test.

Environment variables (all optional): `NOTES_HOSTNAME`, `NOTES_HOST_IP`, `SSH_PORT`,
`SKIP_FIREWALL=1`. See the header of `deploy/install.sh`.

Plaintext tokens are written once to `~/notesapi-tokens.txt` of the invoking user
(mode 0600); the service itself stores only hashes.

### What gets installed where

| Path | Purpose | Owner / mode |
|------|---------|--------------|
| `/opt/notesapi/{app,.venv}` | code and virtualenv | root, read-only for the service |
| `/etc/notesapi/tokens.json` | token hashes and roles | `root:notesapi`, 0640 |
| `/var/lib/notesapi/notes.db` | SQLite database | `notesapi`, 0600 (dir 0750) |
| `/etc/systemd/system/notesapi.service` | service unit with sandboxing | root |
| `/etc/nginx/conf.d/notesapi.conf` | reverse proxy, TLS, rate limit | root |
| `/etc/nginx/tls/` | server key/cert, public CA cert | key 0600 |
| `/etc/ssl/notesapi-ca/` | CA private key | root only, 0700 |

## Verifying

Copy `/etc/nginx/tls/ca.crt` to the client machine and trust it explicitly (no `-k`):

```bash
IP=<server address>; CA=ca.crt
V=$(awk '$1=="viewer"{print $3}' ~/notesapi-tokens.txt)   # on the server
E=$(awk '$1=="editor"{print $3}' ~/notesapi-tokens.txt)
A=$(awk '$1=="admin"{print $3}'  ~/notesapi-tokens.txt)

curl -i http://$IP/health                                   # 301 -> https
curl -i --cacert $CA https://$IP/health                     # 200
curl -i --cacert $CA https://$IP/notes                      # 401
curl -i --cacert $CA -H "Authorization: Bearer $V" https://$IP/notes                  # 200
curl -i --cacert $CA -X DELETE -H "Authorization: Bearer $E" https://$IP/notes/1      # 403
curl -m 3 http://$IP:8000/health                            # timeout: port 8000 is closed
for i in $(seq 1 60); do curl -s -o /dev/null -w '%{http_code}\n' --cacert $CA https://$IP/health; done | sort | uniq -c   # 200 and 429
```

All of the checks above (plus the role matrix, rate limit and log inspection) are
automated in one script that prints `PASS`/`FAIL` for each item:

```bash
bash tools/demo.sh          # PAUSE=1 bash tools/demo.sh  when recording a video
```

Useful server-side checks:

```bash
systemctl status notesapi
journalctl -u notesapi -n 50 --no-pager
sudo nginx -T | less
systemd-analyze security notesapi --no-pager
```

## Development

```bash
python -m venv .venv && source .venv/bin/activate
pip install -r requirements-dev.txt
pytest                      # role x endpoint matrix, 404, 422, headers
python tools/make_tokens.py /tmp/tokens.json
NOTESAPI_TOKENS_FILE=/tmp/tokens.json NOTESAPI_DB=/tmp/notes.db \
  uvicorn app.main:app --host 127.0.0.1 --port 8000
```

Settings come from environment variables: `NOTESAPI_TOKENS_FILE`, `NOTESAPI_DB`,
`NOTESAPI_DOCS=1` (enables `/docs`, off by default).

## Repository layout

```
app/        FastAPI application (main.py, auth.py, storage.py)
tests/      pytest role matrix
tools/      make_tokens.py — token and hash generator
deploy/     install.sh, make_certs.sh, notesapi.service, nginx-notesapi.conf
requirements.txt / requirements.lock / requirements-dev.txt
```
