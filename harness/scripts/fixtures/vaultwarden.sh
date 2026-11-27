#!/usr/bin/env bash
# Fixture: vaultwarden (SQLite) with 3 users, 50 items each, one 1 MiB
# attachment each. Accounts and ciphers are seeded through the server REST API
# by vw-fixture.js; no SMTP is configured, hence SIGNUPS_VERIFY=false.
set -euo pipefail

NAME="${NAME:-vpsfit-vw}"
: "${IMAGE:?set IMAGE, e.g. vaultwarden/server:1.37.5}"
PORT="${PORT:-8080}"
DATA_DIR="${DATA_DIR:-/opt/vpsfit/data/vaultwarden}"
CALIB_DIR="${CALIB_DIR:-/opt/vpsfit}"
VW_USERS="${VW_USERS:-3}"
VW_ITEMS="${VW_ITEMS:-50}"
VW_ATTACHMENTS="${VW_ATTACHMENTS:-1}"
VW_ATTACHMENT_BYTES="${VW_ATTACHMENT_BYTES:-1048576}"

mkdir -p "$DATA_DIR"
rm -rf "$DATA_DIR"
mkdir -p "$DATA_DIR"
docker rm -f "$NAME" >/dev/null 2>&1 || true
docker pull -q "$IMAGE" >/dev/null
docker run -d --name "$NAME" \
  --memory=1g --memory-swap=1g \
  -p "127.0.0.1:${PORT}:80" \
  -e SIGNUPS_ALLOWED=true \
  -e SIGNUPS_VERIFY=false \
  -e "DOMAIN=http://127.0.0.1:${PORT}" \
  -v "${DATA_DIR}:/data" \
  "$IMAGE" >/dev/null

echo "waiting for vaultwarden on 127.0.0.1:$PORT"
ready=0
for _ in $(seq 1 90); do
  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/alive" || true)
  if [ "$code" = "200" ]; then
    ready=1
    break
  fi
  sleep 1
done
if [ "$ready" -ne 1 ]; then
  echo "vaultwarden did not become ready" >&2
  docker logs "$NAME" >&2 || true
  exit 1
fi

echo "seeding $VW_USERS users with $VW_ITEMS items each"
docker run --rm --network host \
  -v "${CALIB_DIR}:/calib:ro" \
  -e "VW_URL=http://127.0.0.1:${PORT}" \
  -e "VW_USERS=${VW_USERS}" \
  -e "VW_ITEMS=${VW_ITEMS}" \
  -e "VW_ATTACHMENTS=${VW_ATTACHMENTS}" \
  -e "VW_ATTACHMENT_BYTES=${VW_ATTACHMENT_BYTES}" \
  node:22-alpine node /calib/fixtures/vw-fixture.js

echo "verify fixture state"
users=$(sqlite3 "$DATA_DIR/db.sqlite3" 'select count(*) from users;')
ciphers=$(sqlite3 "$DATA_DIR/db.sqlite3" 'select count(*) from ciphers;')
attachments=$(sqlite3 "$DATA_DIR/db.sqlite3" 'select count(*) from attachments;')
echo "users=$users ciphers=$ciphers attachments=$attachments"
if [ "$users" != "$VW_USERS" ] || [ "$ciphers" != "$((VW_USERS * VW_ITEMS))" ] \
   || [ "$attachments" != "$((VW_USERS * VW_ATTACHMENTS))" ]; then
  echo "fixture verification failed" >&2
  exit 1
fi

echo "$NAME ready with $ciphers items on 127.0.0.1:$PORT"
