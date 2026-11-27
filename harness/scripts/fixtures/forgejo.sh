#!/usr/bin/env bash
# Fixture: Forgejo (SQLite) with 3 users, 10 repositories, 50 issues and 100
# commits pushed over HTTP. Repositories are created through the API, then the
# shell pushes real git objects so the volume is not just database rows.
set -euo pipefail

NAME="${NAME:-vpsfit-forgejo}"
: "${IMAGE:?set IMAGE, e.g. codeberg.org/forgejo/forgejo:17.0.2}"
PORT="${PORT:-3000}"
DATA_DIR="${DATA_DIR:-/opt/vpsfit/data/forgejo}"
CALIB_DIR="${CALIB_DIR:-/opt/vpsfit}"
FG_OWNER="${FG_OWNER:-vpsfit}"
FG_PASS="${FG_PASS:-vpsfit-fixture-only}"
FG_REPOS="${FG_REPOS:-10}"
FG_ISSUES="${FG_ISSUES:-5}"
FG_COMMITS="${FG_COMMITS:-10}"

mkdir -p "$DATA_DIR"
rm -rf "$DATA_DIR"
mkdir -p "$DATA_DIR"
docker rm -f "$NAME" >/dev/null 2>&1 || true
docker pull -q "$IMAGE" >/dev/null
docker run -d --name "$NAME" \
  --memory=1g --memory-swap=1g \
  -p "127.0.0.1:${PORT}:3000" \
  -e GITEA__database__DB_TYPE=sqlite3 \
  -e "GITEA__server__ROOT_URL=http://127.0.0.1:${PORT}/" \
  -e GITEA__server__HTTP_PORT=3000 \
  -e GITEA__server__DOMAIN=127.0.0.1 \
  -e GITEA__security__INSTALL_LOCK=true \
  -e GITEA__service__DISABLE_REGISTRATION=true \
  -e GITEA__repository__DEFAULT_BRANCH=main \
  -v "${DATA_DIR}:/data" \
  "$IMAGE" >/dev/null

echo "waiting for forgejo on 127.0.0.1:$PORT"
ready=0
for _ in $(seq 1 120); do
  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/api/healthz" || true)
  if [ "$code" = "200" ]; then
    ready=1
    break
  fi
  sleep 1
done
if [ "$ready" -ne 1 ]; then
  echo "forgejo did not become ready" >&2
  docker logs "$NAME" >&2 || true
  exit 1
fi

echo "creating users"
for u in 2 3; do
  docker exec -u git "$NAME" forgejo admin user create \
    --username "user$u" \
    --password "$FG_PASS" \
    --email "user$u@example.com" \
    --must-change-password=false >/dev/null
done
docker exec -u git "$NAME" forgejo admin user create \
  --username "$FG_OWNER" \
  --password "$FG_PASS" \
  --email "${FG_OWNER}@example.com" \
  --admin \
  --must-change-password=false >/dev/null
token=$(docker exec -u git "$NAME" forgejo admin user generate-access-token \
  --username "$FG_OWNER" --token-name vpsfit-fixture --scopes all --raw | tail -n1)
if [ -z "$token" ]; then
  echo "could not create an API token" >&2
  exit 1
fi

echo "seeding $FG_REPOS repositories with $FG_ISSUES issues each"
python3 "$CALIB_DIR/fixtures/forgejo-seed.py" "$PORT" "$token" "$FG_REPOS" "$FG_ISSUES" "$FG_OWNER"

echo "pushing $FG_COMMITS commits to each repository"
seed=$(mktemp -d)
export GIT_AUTHOR_NAME="VPSFit Fixture" GIT_AUTHOR_EMAIL="fixture@example.com"
export GIT_COMMITTER_NAME="VPSFit Fixture" GIT_COMMITTER_EMAIL="fixture@example.com"
export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
export TZ=UTC
for i in $(seq 1 "$FG_REPOS"); do
  repo=$(printf 'fixture-repo-%02d' "$i")
  work="$seed/$repo"
  mkdir -p "$work"
  (
    cd "$work"
    git init -q -b main
    for c in $(seq 1 "$FG_COMMITS"); do
      printf 'fixture line %s\n' "$c" >> README.md
      git add README.md
      git commit -q -m "commit $c"
    done
    git remote add origin "http://${FG_OWNER}:${token}@127.0.0.1:${PORT}/${FG_OWNER}/${repo}.git"
    git push -q origin main
    count=$(git rev-list --count main)
    if [ "$count" != "$FG_COMMITS" ]; then
      echo "push verification failed for $repo: $count commits" >&2
      exit 1
    fi
  )
done
rm -rf "$seed"

echo "verify fixture state"
users=$(sqlite3 "$DATA_DIR/gitea/gitea.db" 'select count(*) from user;')
repos=$(sqlite3 "$DATA_DIR/gitea/gitea.db" 'select count(*) from repository;')
issues=$(sqlite3 "$DATA_DIR/gitea/gitea.db" 'select count(*) from issue;')
echo "users=$users repos=$repos issues=$issues"
if [ "$users" != "3" ] || [ "$repos" != "$FG_REPOS" ] || [ "$issues" != "$((FG_REPOS * FG_ISSUES))" ]; then
  echo "fixture verification failed" >&2
  exit 1
fi

echo "$NAME ready with $repos repositories on 127.0.0.1:$PORT"
