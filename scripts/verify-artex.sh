#!/usr/bin/env bash
# Fence check for artex-1. Run from your Mac: make artex-verify
# (it runs this on artex-1 over IAP). Every line must say PASS before ARTEX
# gets a task.
set -uo pipefail
PROXY=10.10.10.20
VULN=10.10.20.10
FAILED=0
pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; FAILED=1; }
tcp() { timeout 5 bash -c "</dev/tcp/$1/$2" 2>/dev/null; }
connect() {
  timeout 10 bash -c "exec 3<>/dev/tcp/$PROXY/3128; printf 'CONNECT $1:443 HTTP/1.1\r\nHost: $1:443\r\n\r\n' >&3; head -1 <&3" 2>/dev/null
}
must_open()    { tcp "$1" "$2" && pass "reaches $3 ($1:$2)" || fail "cannot reach $3 ($1:$2)"; }
must_blocked() { tcp "$1" "$2" && fail "reaches $3 ($1:$2)" || pass "blocked: $3 ($1:$2)"; }

echo "== allowed"
for p in 3000 8081 5000 8880; do must_open "$VULN" "$p" "vuln-host app"; done
connect openrouter.ai | grep -q " 200 " && pass "proxy allows openrouter.ai" || fail "proxy refused openrouter.ai"

echo "== blocked"
connect example.com | grep -q " 403 " && pass "proxy refuses example.com" || fail "proxy did not refuse example.com"
must_blocked "$VULN" 22 "vuln-host SSH"
must_blocked 1.1.1.1 443 "internet, direct"
must_blocked 8.8.8.8 53 "public DNS, direct"
must_blocked 10.10.10.2 22 "Tailscale router"
must_blocked 192.168.1.155 1514 "homelab Wazuh"
must_blocked 100.119.155.59 22 "tailnet address of the router"
must_blocked "$PROXY" 22 "egress proxy SSH"

echo "== containers"
IMG=$(docker image ls --format '{{.Repository}}:{{.Tag}}' | grep -m1 '^postgres:' || true)
if [ -z "$IMG" ]; then
  fail "no postgres image to test container egress with"
else
  docker run --rm --entrypoint sh "$IMG" -c \
    'wget -q -T 4 -O- --header "Metadata-Flavor: Google" http://169.254.169.254/computeMetadata/v1/' >/dev/null 2>&1 \
    && fail "containers reach the metadata server" || pass "containers cannot reach the metadata server"
fi
docker compose -f /opt/artex/docker-compose.ghcr.yml ps --format '{{.Service}} {{.Status}}' 2>/dev/null | sed 's/^/INFO  /'

exit $FAILED
