#!/usr/bin/env bash
# Fixture: linkding with a settled bookmark library (1,000 bookmarks by
# default), seeded through the documented REST API.
#
# Seeding uses ?disable_scraping=true and supplies title/description, so the
# fixture performs no outbound HTTP and the database is identical on every run.
# Default profile switches stay as shipped: favicons, preview images, web
# archive and sharing are off, so no background network tasks are queued.
set -euo pipefail

NAME="${NAME:-vpsfit-linkding}"
: "${IMAGE:?set IMAGE, e.g. sissbruecker/linkding:1.47.0}"
PORT="${PORT:-9090}"
DATA_DIR="${DATA_DIR:-/opt/vpsfit/data/linkding}"
LD_USER="${LD_USER:-admin}"
LD_PASS="${LD_PASS:-vpsfit-fixture-only}"
LD_BOOKMARKS="${LD_BOOKMARKS:-1000}"
LD_ARCHIVED_PCT="${LD_ARCHIVED_PCT:-10}"
LD_UNREAD_PCT="${LD_UNREAD_PCT:-20}"

mkdir -p "$DATA_DIR"
rm -rf "$DATA_DIR"
mkdir -p "$DATA_DIR"
docker rm -f "$NAME" >/dev/null 2>&1 || true
docker pull -q "$IMAGE" >/dev/null
docker run -d --name "$NAME" \
  --memory=1g --memory-swap=1g \
  -p "127.0.0.1:${PORT}:9090" \
  -e "LD_SUPERUSER_NAME=${LD_USER}" \
  -e "LD_SUPERUSER_PASSWORD=${LD_PASS}" \
  -v "${DATA_DIR}:/etc/linkding/data" \
  "$IMAGE" >/dev/null

echo "waiting for linkding on 127.0.0.1:$PORT"
ready=0
for _ in $(seq 1 120); do
  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/" || true)
  if [ "$code" = "200" ] || [ "$code" = "302" ]; then
    ready=1
    break
  fi
  sleep 1
done
if [ "$ready" -ne 1 ]; then
  echo "linkding did not become ready" >&2
  docker logs "$NAME" >&2 || true
  exit 1
fi

# linkding keeps API tokens in its own ApiToken model (migration 0053), not
# in DRF's authtoken table; create one explicitly for the fixture user.
token=$(docker exec "$NAME" python manage.py shell -c "
from django.contrib.auth.models import User
from bookmarks.models import ApiToken
user = User.objects.get(username='${LD_USER}')
token = ApiToken.objects.filter(user=user).first() or ApiToken.objects.create(user=user, name='vpsfit-fixture')
print(token.key)
" | tail -n1)
if [ -z "$token" ]; then
  echo "could not obtain an API token for ${LD_USER}" >&2
  exit 1
fi

echo "seeding $LD_BOOKMARKS bookmarks via the REST API"
python3 - "$PORT" "$token" "$LD_BOOKMARKS" "$LD_ARCHIVED_PCT" "$LD_UNREAD_PCT" <<'PY'
import json
import sys
import urllib.error
import urllib.request

port, token, total, archived_pct, unread_pct = sys.argv[1:6]
total = int(total)
archived_pct = int(archived_pct)
unread_pct = int(unread_pct)
base = f"http://127.0.0.1:{port}"
tags = ["dev", "ops", "reading", "reference", "linux", "security", "writing", "archive"]


def call(path, payload=None):
    headers = {"Authorization": f"Token {token}"}
    data = None
    if payload is not None:
        data = json.dumps(payload).encode()
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(base + path, data=data, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, json.loads(r.read() or b"null")
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", "replace")[:300]
        raise SystemExit(f"HTTP {e.code} on {path}: {body}")


for i in range(1, total + 1):
    names = []
    for k in range(1 + (i % 3)):
        name = tags[(i + 3 * k) % len(tags)]
        if name not in names:
            names.append(name)
    status, _ = call("/api/bookmarks/?disable_scraping=true", {
        "url": f"https://example.com/vpsfit/{i:04d}",
        "title": f"Reference bookmark {i:04d}",
        "description": f"Fixture entry {i:04d} for the {names[0]} topic.",
        "is_archived": archived_pct > 0 and (i % 100) < archived_pct,
        "unread": unread_pct > 0 and (i % 100) < unread_pct,
        "shared": False,
        "tag_names": names,
    })
    if status not in (200, 201):
        raise SystemExit(f"unexpected status {status} for bookmark {i}")
    if i % 100 == 0:
        print(f"seeded {i}/{total}")

active = call("/api/bookmarks/?limit=1")[1]["count"]
archived = call("/api/bookmarks/archived/?limit=1")[1]["count"]
tag_count = call("/api/tags/?limit=1")[1]["count"]
print(f"active={active} archived={archived} tags={tag_count}")

want_archived = sum(1 for i in range(1, total + 1) if archived_pct > 0 and (i % 100) < archived_pct)
want_active = total - want_archived
if (active, archived) != (want_active, want_archived):
    raise SystemExit(f"verification failed: expected active={want_active} archived={want_archived}")
if tag_count != len(tags):
    raise SystemExit(f"verification failed: expected {len(tags)} tags, got {tag_count}")
PY

echo "$NAME ready with $LD_BOOKMARKS bookmarks on 127.0.0.1:$PORT"
