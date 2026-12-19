#!/usr/bin/env bash
# Demonstration and acceptance checks for the Notes API. Run on the server:
#   bash tools/demo.sh
# Environment (all optional):
#   TOKENS_FILE    plaintext tokens written by install.sh   (default ~/notesapi-tokens.txt)
#   CA             CA certificate                            (default /etc/nginx/tls/ca.crt)
#   NOTES_HOST_IP  address of the server                     (default: first address)
#   BASE           base URL                                  (default https://$NOTES_HOST_IP)
#   PAUSE          seconds to wait after each check (handy when recording a video)
set -u

TOKENS_FILE="${TOKENS_FILE:-$HOME/notesapi-tokens.txt}"
CA="${CA:-/etc/nginx/tls/ca.crt}"
IP="${NOTES_HOST_IP:-$(hostname -I | awk '{print $1}')}"
BASE="${BASE:-https://$IP}"
PAUSE="${PAUSE:-0}"

[ -r "$TOKENS_FILE" ] || { echo "tokens file not found: $TOKENS_FILE" >&2; exit 2; }
[ -r "$CA" ] || { echo "CA certificate not found: $CA" >&2; exit 2; }

declare -A TOK
for r in viewer editor admin; do
  TOK[$r]=$(awk -v r="$r" '$1==r{print $3}' "$TOKENS_FILE")
  [ -n "${TOK[$r]}" ] || { echo "no $r token in $TOKENS_FILE" >&2; exit 2; }
done

if [ -t 1 ]; then G=$'\033[32m'; R=$'\033[31m'; C=$'\033[1;36m'; N=$'\033[0m'; else G=; R=; C=; N=; fi
PASS=0; FAIL=0; BODY=""
TMP=$(mktemp); PATFILE=$(mktemp)
trap 'rm -f "$TMP" "$PATFILE"' EXIT

say() { printf '\n%s## %s%s\n' "$C" "$*" "$N"; }

verdict() { # verdict <0 = ok> <text>
  if [ "$1" = 0 ]; then PASS=$((PASS + 1)); printf '  %sPASS%s  %s\n' "$G" "$N" "$2"
  else FAIL=$((FAIL + 1)); printf '  %sFAIL%s  %s\n' "$R" "$N" "$2"; fi
  sleep "$PAUSE"
}

req() { # req <expected status> <who: none|bad|viewer|editor|admin> <METHOD> <path> [json body]
  local want=$1 who=$2 method=$3 path=$4 body=${5:-}
  local args=(-s -m 5 -o "$TMP" -w '%{http_code}' --cacert "$CA" -X "$method")
  case $who in
    none) ;;
    bad)  args+=(-H "Authorization: Bearer not-a-real-token") ;;
    *)    args+=(-H "Authorization: Bearer ${TOK[$who]}") ;;
  esac
  [ -n "$body" ] && args+=(-H 'Content-Type: application/json' -d "$body")
  local got; got=$(curl "${args[@]}" "$BASE$path")
  BODY=$(cat "$TMP")
  local ok=1; [ "$got" = "$want" ] && ok=0
  verdict "$ok" "$(printf '%-7s %-6s %-11s -> %s (expected %s)  %.60s' "$who" "$method" "$path" "$got" "$want" "$BODY")"
}

# Reading the logs needs root; ask for the password once, before the demo starts.
sudo -v

say "1. Services and network exposure"
for s in nginx notesapi; do
  systemctl is-active --quiet "$s"; verdict $? "service $s is active"
done
addrs=$(ss -tln 'sport = :8000' | awk 'NR>1{print $4}' | paste -sd' ')
printf '  listeners on port 8000: %s\n' "${addrs:-none}"
[ "$addrs" = "127.0.0.1:8000" ]; verdict $? "uvicorn listens on loopback only"
curl -s -m 3 -o /dev/null "http://$IP:8000/health"; rc=$?
[ "$rc" = 7 ]; verdict $? "direct access to port 8000 on $IP is refused (curl exit $rc)"

say "2. Transport security"
got=$(curl -s -m 5 -o /dev/null -w '%{http_code} %{redirect_url}' "http://$IP/health")
[ "${got%% *}" = 301 ]; verdict $? "HTTP is redirected to HTTPS: $got"
curl -s -m 5 -o /dev/null "https://$IP/health"; rc=$?
[ "$rc" = 60 ]; verdict $? "client without the CA certificate rejects the server (curl exit $rc)"
req 200 none GET /health

say "3. Authentication: missing and wrong tokens"
req 401 none GET /notes
req 401 bad  GET /notes

say "4. Authorization by role"
NOTE='{"title":"demo","body":"hello"}'
req 200 viewer GET    /notes
req 403 viewer POST   /notes "$NOTE"
req 201 editor POST   /notes "$NOTE"
ID=$(printf '%s' "$BODY" | sed -n 's/.*"id":\([0-9]*\).*/\1/p'); ID=${ID:-1}
req 200 editor PUT    "/notes/$ID" '{"title":"demo","body":"edited"}'
req 403 viewer DELETE "/notes/$ID"
req 403 editor DELETE "/notes/$ID"
req 204 admin  DELETE "/notes/$ID"
req 404 viewer GET    "/notes/$ID"

say "5. Rate limiting (60 quick requests to /health)"
sleep 2
out=$(for _ in $(seq 1 60); do curl -s -o /dev/null -w '%{http_code}\n' --cacert "$CA" "$BASE/health"; done)
n200=$(grep -c '^200$' <<<"$out"); n429=$(grep -c '^429$' <<<"$out")
[ "$n200" -gt 0 ] && [ "$n429" -gt 0 ]; verdict $? "200 x $n200, 429 x $n429"

say "6. Tokens do not leak into logs"
printf '%s\n' "${TOK[viewer]}" "${TOK[editor]}" "${TOK[admin]}" > "$PATFILE"
# The tokens are read from a file, never put on a sudo command line (sudo logs those).
n1=$(sudo cat /var/log/nginx/access.log /var/log/nginx/error.log | grep -cFf "$PATFILE")
n2=$(sudo journalctl -u notesapi -u nginx --no-pager | grep -cFf "$PATFILE")
[ "$n1" = 0 ]; verdict $? "nginx access/error logs: $n1 lines containing a token"
[ "$n2" = 0 ]; verdict $? "journal (notesapi, nginx): $n2 lines containing a token"

printf '\n%s: %s%d passed%s, %s%d failed%s\n' "Result" "$G" "$PASS" "$N" "$R" "$FAIL" "$N"
[ "$FAIL" = 0 ]
