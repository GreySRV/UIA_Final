#!/usr/bin/env bash
# One-command deployment of the Notes API on a clean Debian/Ubuntu host.
#
# Usage (from a clone of the repository):
#   sudo bash deploy/install.sh
#
# Optional environment variables:
#   NOTES_HOSTNAME  DNS name placed in the TLS certificate    (default: notesapi.test)
#   NOTES_HOST_IP   IP address placed in the TLS certificate  (default: first address of this host)
#   SSH_PORT        SSH port kept open in the firewall        (default: 22)
#   SKIP_FIREWALL   set to 1 to leave the firewall untouched
#
# The script is idempotent: existing tokens and certificates are kept,
# application code, nginx config and the systemd unit are refreshed.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_USER=notesapi
APP_DIR=/opt/notesapi
CONF_DIR=/etc/notesapi
TLS_DIR=/etc/nginx/tls
NOTES_HOSTNAME="${NOTES_HOSTNAME:-notesapi.test}"
NOTES_HOST_IP="${NOTES_HOST_IP:-$(hostname -I | awk '{print $1}')}"
SSH_PORT="${SSH_PORT:-22}"
OWNER="${SUDO_USER:-root}"
OWNER_HOME="$(getent passwd "$OWNER" | cut -d: -f6)"
TOKENS_OUT="$OWNER_HOME/notesapi-tokens.txt"

step() { printf '\n==> %s\n' "$*"; }
die()  { echo "error: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run as root: sudo bash deploy/install.sh"
command -v apt-get >/dev/null || die "this script supports Debian/Ubuntu (apt) only"
[ -f "$REPO_DIR/requirements.lock" ] || die "requirements.lock not found in $REPO_DIR"
[ -n "$NOTES_HOST_IP" ] || die "cannot detect the IP address; set NOTES_HOST_IP"

step "Installing packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq nginx python3-venv ufw openssl curl

step "Creating service account '$APP_USER'"
if ! id -u "$APP_USER" >/dev/null 2>&1; then
  useradd --system --user-group --no-create-home --shell /usr/sbin/nologin "$APP_USER"
else
  echo "user exists, keeping it"
fi

step "Installing application into $APP_DIR (owned by root, read-only for the service)"
install -d -m 0755 "$APP_DIR"
rm -rf "$APP_DIR/app"
cp -r "$REPO_DIR/app" "$APP_DIR/app"
find "$APP_DIR/app" -name __pycache__ -type d -prune -exec rm -rf {} +
chown -R root:root "$APP_DIR/app"
chmod -R a+rX "$APP_DIR/app"
[ -d "$APP_DIR/.venv" ] || python3 -m venv "$APP_DIR/.venv"
"$APP_DIR/.venv/bin/pip" install -q -r "$REPO_DIR/requirements.lock"

step "Tokens (only SHA-256 hashes are stored for the service)"
install -d -m 0750 -o root -g "$APP_USER" "$CONF_DIR"
if [ ! -f "$CONF_DIR/tokens.json" ]; then
  install -m 0600 -o "$OWNER" -g "$(id -gn "$OWNER")" /dev/null "$TOKENS_OUT"
  python3 "$REPO_DIR/tools/make_tokens.py" "$CONF_DIR/tokens.json" > "$TOKENS_OUT"
  chown root:"$APP_USER" "$CONF_DIR/tokens.json"
  chmod 0640 "$CONF_DIR/tokens.json"
  echo "plaintext tokens saved once to $TOKENS_OUT (mode 0600)"
else
  echo "tokens.json exists, keeping it"
fi

step "TLS certificates (private CA, server certificate for $NOTES_HOSTNAME / $NOTES_HOST_IP)"
if [ ! -f "$TLS_DIR/notesapi.crt" ]; then
  bash "$REPO_DIR/deploy/make_certs.sh" "$NOTES_HOSTNAME" "$NOTES_HOST_IP"
else
  echo "certificate exists, keeping it (delete $TLS_DIR/notesapi.* to reissue)"
fi

step "Configuring nginx"
install -m 0644 "$REPO_DIR/deploy/nginx-notesapi.conf" /etc/nginx/conf.d/notesapi.conf
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl enable nginx
systemctl restart nginx

step "Installing and starting the systemd unit"
install -m 0644 "$REPO_DIR/deploy/notesapi.service" /etc/systemd/system/notesapi.service
systemctl daemon-reload
systemctl enable notesapi
systemctl restart notesapi

if [ "${SKIP_FIREWALL:-0}" != "1" ]; then
  step "Configuring firewall (ufw): allow ${SSH_PORT}, 80, 443; deny everything else inbound"
  ufw allow "${SSH_PORT}/tcp"
  ufw allow 80/tcp
  ufw allow 443/tcp
  ufw --force enable
fi

step "Smoke test"
ok=0
for _ in $(seq 1 20); do
  if curl -fsS --cacert "$TLS_DIR/ca.crt" "https://$NOTES_HOST_IP/health" >/dev/null 2>&1; then
    ok=1; break
  fi
  sleep 1
done
if [ "$ok" != 1 ]; then
  journalctl -u notesapi -n 20 --no-pager || true
  die "health check over HTTPS failed"
fi
curl -sS --cacert "$TLS_DIR/ca.crt" "https://$NOTES_HOST_IP/health"; echo

cat <<MSG

Done.
  API:            https://$NOTES_HOST_IP/
  CA certificate: $TLS_DIR/ca.crt   (copy it to clients and use: curl --cacert ca.crt ...)
  Tokens:         $TOKENS_OUT
MSG
