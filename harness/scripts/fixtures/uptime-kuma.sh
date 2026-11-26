#!/usr/bin/env bash
# Stage B/C fixture: Uptime Kuma + 10 self-monitors, created 6 s apart.
# UNVERIFIED: the setup/add socket.io events are not a stable public API.
# If this fails, use the manual fallback in runbook.md.
set -euo pipefail

NAME="${NAME:-vpsfit-uk}"
: "${IMAGE:?set IMAGE, e.g. louislam/uptime-kuma:1}"
PORT="${PORT:-3001}"
DATA_DIR="${DATA_DIR:-/opt/vpsfit/data/uk}"
CALIB_DIR="${CALIB_DIR:-/opt/vpsfit}"
UK_USER="${UK_USER:-calib}"
UK_PASS="${UK_PASS:-calib-only-2026}"
UK_MONITORS="${UK_MONITORS:-10}"
UK_GAP_MS="${UK_GAP_MS:-6000}"

mkdir -p "$DATA_DIR"
rm -rf "$DATA_DIR"
mkdir -p "$DATA_DIR"
docker rm -f "$NAME" >/dev/null 2>&1 || true
docker pull -q "$IMAGE" >/dev/null
docker run -d --name "$NAME" \
  --memory=1g --memory-swap=1g \
  -p "127.0.0.1:${PORT}:3001" \
  -v "${DATA_DIR}:/app/data" \
  "$IMAGE" >/dev/null

echo "waiting for uptime-kuma on 127.0.0.1:$PORT"
ready=0
for _ in $(seq 1 90); do
  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/" || true)
  if [ "$code" = "200" ] || [ "$code" = "302" ]; then
    ready=1
    break
  fi
  sleep 1
done
if [ "$ready" -ne 1 ]; then
  echo "uptime-kuma did not become ready" >&2
  docker logs "$NAME" >&2 || true
  exit 1
fi

echo "running fixture client"
docker run --rm --network host \
  -v "${CALIB_DIR}:/calib:ro" \
  -e "UK_URL=http://127.0.0.1:${PORT}" \
  -e "UK_SELF_URL=http://127.0.0.1:${PORT}/" \
  -e "UK_USER=${UK_USER}" \
  -e "UK_PASS=${UK_PASS}" \
  -e "UK_MONITORS=${UK_MONITORS}" \
  -e "UK_GAP_MS=${UK_GAP_MS}" \
  node:22-alpine sh -c 'cd /tmp && npm i --silent socket.io-client@4.7.5 >/dev/null 2>&1 && cp /calib/fixtures/uk-fixture.js /tmp/ && node /tmp/uk-fixture.js'

echo "verify fixture state"
count=$(sqlite3 "$DATA_DIR/kuma.db" 'select count(*) from monitor;' 2>/dev/null || echo 0)
echo "monitor count: $count"
if [ "$count" != "$UK_MONITORS" ]; then
  echo "fixture verification failed: expected $UK_MONITORS monitors" >&2
  exit 1
fi

echo "$NAME ready with $count monitors on 127.0.0.1:$PORT"
