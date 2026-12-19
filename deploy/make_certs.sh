#!/usr/bin/env bash
# Create a private lab CA and a server certificate signed by it.
# Usage: sudo deploy/make_certs.sh <hostname> <ip>
# Output: CA key/cert in $CA_DIR (root only), server key/cert + public CA cert in $TLS_DIR.
set -euo pipefail

HOST="${1:?usage: make_certs.sh <hostname> <ip>}"
IP="${2:?usage: make_certs.sh <hostname> <ip>}"
CA_DIR="${CA_DIR:-/etc/ssl/notesapi-ca}"
TLS_DIR="${TLS_DIR:-/etc/nginx/tls}"

install -d -m 0700 "$CA_DIR"
install -d -m 0755 "$TLS_DIR"

# 1. Certificate authority (created once, reused afterwards)
if [ ! -f "$CA_DIR/ca.key" ]; then
  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$CA_DIR/ca.key"
  chmod 0600 "$CA_DIR/ca.key"
  openssl req -x509 -new -key "$CA_DIR/ca.key" -sha256 -days 3650 \
    -subj "/CN=Notes API Lab CA" -out "$CA_DIR/ca.crt" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign,cRLSign"
fi

# 2. Server key and certificate request
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$TLS_DIR/notesapi.key"
chmod 0600 "$TLS_DIR/notesapi.key"
openssl req -new -key "$TLS_DIR/notesapi.key" -subj "/CN=$HOST" -out "$TLS_DIR/notesapi.csr"

# 3. Sign it with the CA; SAN carries both the name and the IP address
EXT="$(mktemp)"
trap 'rm -f "$EXT"' EXIT
cat > "$EXT" <<EXTEOF
subjectAltName=DNS:$HOST,IP:$IP
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=serverAuth
EXTEOF
openssl x509 -req -in "$TLS_DIR/notesapi.csr" \
  -CA "$CA_DIR/ca.crt" -CAkey "$CA_DIR/ca.key" -CAcreateserial \
  -sha256 -days 365 -extfile "$EXT" -out "$TLS_DIR/notesapi.crt"
rm -f "$TLS_DIR/notesapi.csr"

# 4. Public CA certificate, to be copied to clients that should trust the service
cp "$CA_DIR/ca.crt" "$TLS_DIR/ca.crt"
chmod 0644 "$TLS_DIR/ca.crt" "$TLS_DIR/notesapi.crt"

echo "Server certificate: $TLS_DIR/notesapi.crt"
openssl x509 -in "$TLS_DIR/notesapi.crt" -noout -subject -issuer -dates -ext subjectAltName
