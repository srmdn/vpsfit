#!/usr/bin/env bash
# Stage A fixture: a stateless nginx container under a 1 GB cgroup.
set -euo pipefail

NAME="${NAME:-vpsfit-nginx}"
: "${IMAGE:?set IMAGE, e.g. nginx:1.27-alpine}"
PORT="${PORT:-8080}"

docker rm -f "$NAME" >/dev/null 2>&1 || true
docker pull -q "$IMAGE" >/dev/null
docker run -d --name "$NAME" \
  --memory=1g --memory-swap=1g \
  -p "127.0.0.1:${PORT}:80" \
  "$IMAGE" >/dev/null

for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:${PORT}/" >/dev/null 2>&1; then
    echo "$NAME ready on 127.0.0.1:$PORT"
    exit 0
  fi
  sleep 1
done

echo "$NAME did not become ready" >&2
docker logs "$NAME" >&2 || true
exit 1
