#!/usr/bin/env bash
# vpsfit calibration measurer — runs on the VPS.
# Samples cgroup anon (RSS proxy) + current, drives N sequential requests,
# records disk, then removes the container and prunes images.
set -euo pipefail

: "${CONTAINER:?set CONTAINER}"
: "${RUN_ID:?set RUN_ID}"
: "${PORT:?set PORT}"
: "${IMAGE:?set IMAGE}"
STAGE="${STAGE:-run}"            # a | b | c | run

SOAK_SECONDS="${SOAK_SECONDS:-60}"
IDLE_SECONDS="${IDLE_SECONDS:-60}"
REQUESTS="${REQUESTS:-100}"
OUT_DIR="${OUT_DIR:-/opt/calib/out}"
DATA_DIR="${DATA_DIR:-}"
APP_VERSION="${APP_VERSION:-unknown}"
IMAGE_DIGEST="${IMAGE_DIGEST:-unknown}"
PROVIDER="${PROVIDER:-unknown}"
PLAN="${PLAN:-unknown}"

export RUN_ID STAGE IMAGE IMAGE_DIGEST APP_VERSION PROVIDER PLAN TIER APP_ID APP_NAME IDLE_SECONDS SOAK_SECONDS

RUN_DIR="$OUT_DIR/$RUN_ID"
mkdir -p "$RUN_DIR"
log() { printf '[measure] %s\n' "$*"; }

docker inspect "$CONTAINER" >/dev/null 2>&1 || { echo "container not found: $CONTAINER" >&2; exit 1; }
CID=$(docker inspect -f '{{.Id}}' "$CONTAINER")
CG=$(find /sys/fs/cgroup -maxdepth 3 -type d -name "docker-${CID}*.scope" | head -1 || true)
[ -n "$CG" ] || { echo "cgroup not found for $CONTAINER" >&2; exit 1; }

MEM_MAX=$(cat "$CG/memory.max")
MEM_SWAP_MAX=$(cat "$CG/memory.swap.max" 2>/dev/null || echo "n/a")
log "cgroup=$CG memory.max=$MEM_MAX memory.swap.max=$MEM_SWAP_MAX"

nproc > "$RUN_DIR/nproc.txt"
uname -r > "$RUN_DIR/kernel.txt"
grep -E '^(NAME|VERSION_ID)=' /etc/os-release > "$RUN_DIR/os-release.txt" || true
awk '/^MemTotal:/{print $2}' /proc/meminfo > "$RUN_DIR/memtotal.txt"
docker image inspect -f '{{.Id}} {{.Size}}' "$IMAGE" > "$RUN_DIR/image.txt"
printf '%s\n' "$MEM_MAX" > "$RUN_DIR/memory.max"
printf '%s\n' "$MEM_SWAP_MAX" > "$RUN_DIR/memory.swap.max"

log "soak ${SOAK_SECONDS}s"
sleep "$SOAK_SECONDS"

if ! docker inspect "$CONTAINER" >/dev/null 2>&1; then
  echo "container died during soak" | tee "$RUN_DIR/failure.txt"
fi

log "idle sampling ${IDLE_SECONDS}s at 1 Hz (anon + current)"
: > "$RUN_DIR/idle.csv"
end=$((SECONDS + IDLE_SECONDS))
while [ "$SECONDS" -lt "$end" ]; do
  anon=$(awk '/^anon /{print $2}' "$CG/memory.stat" 2>/dev/null || echo 0)
  cur=$(cat "$CG/memory.current" 2>/dev/null || echo 0)
  avail=$(awk '/^MemAvailable:/{print $2}' /proc/meminfo)
  echo "$(date +%s.%N),$cur,$anon,$avail" >> "$RUN_DIR/idle.csv"
  sleep 1
done

log "peak sampling + ${REQUESTS} sequential requests"
: > "$RUN_DIR/requests.csv"
: > "$RUN_DIR/peak.csv"
touch "$RUN_DIR/.sampling"
(
  while [ -f "$RUN_DIR/.sampling" ]; do
    anon=$(awk '/^anon /{print $2}' "$CG/memory.stat" 2>/dev/null || echo 0)
    cur=$(cat "$CG/memory.current" 2>/dev/null || echo 0)
    echo "$(date +%s.%N),$cur,$anon" >> "$RUN_DIR/peak.csv" || true
    sleep 0.05
  done
) &
PEAK_PID=$!
for _ in $(seq 1 "$REQUESTS"); do
  curl -sS --max-time 10 -H 'Connection: close' -o /dev/null \
    -w '%{http_code},%{time_total}\n' "http://127.0.0.1:${PORT}/" \
    >> "$RUN_DIR/requests.csv" || echo '000,0' >> "$RUN_DIR/requests.csv"
done
rm -f "$RUN_DIR/.sampling"
wait "$PEAK_PID" 2>/dev/null || true

cat "$CG/memory.peak" > "$RUN_DIR/memory.peak" 2>/dev/null || echo 0 > "$RUN_DIR/memory.peak"
cat "$CG/memory.events" > "$RUN_DIR/memory.events" 2>/dev/null || true
cp "$CG/memory.stat" "$RUN_DIR/memory.stat.final" 2>/dev/null || true

# Volume is defined as the data directory after a checkpoint; cover every
# known fixture database rather than only Uptime Kuma.
if [ -n "$DATA_DIR" ]; then
  : > "$RUN_DIR/wal-checkpoint.txt"
  for db in kuma.db db.sqlite3 gitea/gitea.db; do
    if [ -f "$DATA_DIR/$db" ]; then
      echo "== $db" >> "$RUN_DIR/wal-checkpoint.txt"
      sqlite3 "$DATA_DIR/$db" 'PRAGMA busy_timeout=5000; PRAGMA wal_checkpoint(TRUNCATE);' >> "$RUN_DIR/wal-checkpoint.txt" 2>&1 || true
    fi
  done
fi
if [ -n "$DATA_DIR" ] && [ -d "$DATA_DIR" ]; then
  du -sb "$DATA_DIR" > "$RUN_DIR/data-dir.txt" 2>/dev/null || true
fi
docker system df --format '{{json .}}' > "$RUN_DIR/system-df-before.txt"
docker stats --no-stream --format '{{json .}}' "$CONTAINER" > "$RUN_DIR/docker-stats.txt" 2>/dev/null || true

log "remove container + prune images + record disk"
docker rm -f "$CONTAINER" > "$RUN_DIR/remove.txt" 2>&1 || true
docker image prune -af > "$RUN_DIR/prune.txt" 2>&1 || true
docker system df --format '{{json .}}' > "$RUN_DIR/system-df-after.txt"
df -B1 / > "$RUN_DIR/df-after.txt"

log "assemble run.json"
python3 - "$RUN_DIR" <<'PY'
import csv, json, os, statistics, sys, datetime

d = sys.argv[1]

def read(path, default=""):
    try:
        with open(os.path.join(d, path), encoding="utf-8", errors="replace") as f:
            return f.read().strip()
    except FileNotFoundError:
        return default

def mib(v):
    try:
        return round(int(v) / (1024 * 1024), 2)
    except (TypeError, ValueError):
        return None

def rows(name):
    out = []
    try:
        with open(os.path.join(d, name), newline="", encoding="utf-8") as f:
            for r in csv.reader(f):
                if r:
                    out.append(r)
    except FileNotFoundError:
        pass
    return out

idle = []
for r in rows("idle.csv"):
    if len(r) >= 4:
        try:
            idle.append((float(r[0]), int(r[1]), int(r[2]), int(r[3])))
        except ValueError:
            pass

def window_medians(samples, field, width=60.0):
    if not samples:
        return []
    t0 = samples[0][0]
    buckets = {}
    for s in samples:
        idx = int((s[0] - t0) // width)
        buckets.setdefault(idx, []).append(s[field])
    return [round(statistics.median(v) / (1024 * 1024), 2) for _, v in sorted(buckets.items())]

anon_vals = [s[2] for s in idle]
cur_vals = [s[1] for s in idle]

peak = []
for r in rows("peak.csv"):
    if len(r) >= 3:
        try:
            peak.append((int(r[1]), int(r[2])))
        except ValueError:
            pass
peak_anon = max((p[1] for p in peak), default=0)
peak_cur = max((p[0] for p in peak), default=0)

reqs = []
for r in rows("requests.csv"):
    if len(r) >= 2:
        try:
            reqs.append((r[0], float(r[1])))
        except ValueError:
            pass
codes = {}
for c, _ in reqs:
    codes[c] = codes.get(c, 0) + 1
times = sorted(t for _, t in reqs)
def pct(vals, p):
    if not vals:
        return None
    k = max(0, min(len(vals) - 1, int(round((len(vals) - 1) * p))))
    return vals[k]

events = {}
for line in read("memory.events").splitlines():
    parts = line.split()
    if len(parts) == 2 and parts[1].isdigit():
        events[parts[0]] = int(parts[1])

image_parts = read("image.txt").split()
image_id = image_parts[0] if image_parts else None
image_size = int(image_parts[1]) if len(image_parts) > 1 and image_parts[1].isdigit() else None

data_dir = read("data-dir.txt").split()
volume_bytes = int(data_dir[0]) if data_dir and data_dir[0].isdigit() else None

df_lines = read("df-after.txt").splitlines()
df_avail = None
for line in df_lines[1:]:
    parts = line.split()
    if len(parts) >= 4 and parts[3].isdigit():
        df_avail = int(parts[3])
        break

def df_json(name):
    out = []
    for line in read(name).splitlines():
        line = line.strip()
        if line.startswith("{"):
            try:
                out.append(json.loads(line))
            except json.JSONDecodeError:
                pass
    return out

record = {
    "schema_version": 1,
    "method_version": "v2",
    "run_id": os.environ.get("RUN_ID"),
    "stage": os.environ.get("STAGE"),
    "captured_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "tier": os.environ.get("TIER", ""),
    "app": {
        "id": os.environ.get("APP_ID", ""),
        "name": os.environ.get("APP_NAME", os.environ.get("STAGE", "unknown")),
        "version": os.environ.get("APP_VERSION", "unknown"),
        "image": os.environ.get("IMAGE"),
        "image_digest": os.environ.get("IMAGE_DIGEST", "unknown"),
        "image_id": image_id,
    },
    "host": {
        "provider": os.environ.get("PROVIDER", "unknown"),
        "plan": os.environ.get("PLAN", "unknown"),
        "vcpu": int(read("nproc.txt") or 0),
        "memory_mb": round(int(read("memtotal.txt") or 0) / 1024),
        "kernel": read("kernel.txt"),
        "os": read("os-release.txt").replace('"', "").replace("\n", " "),
    },
    "cgroup": {
        "memory_max_bytes": int(read("memory.max") or 0),
        "memory_swap_max_bytes": read("memory.swap.max"),
    },
    "metrics": {
        "idle_window_seconds": float(os.environ.get("IDLE_SECONDS", 60)),
        "soak_seconds": float(os.environ.get("SOAK_SECONDS", 60)),
        "idle_anon_mb": {
            "median": round(statistics.median(anon_vals) / (1024 * 1024), 2) if anon_vals else None,
            "max": mib(max(anon_vals, default=0)),
            "window_medians": window_medians(idle, 2),
            "samples": len(anon_vals),
        },
        "idle_current_mb": {
            "median": round(statistics.median(cur_vals) / (1024 * 1024), 2) if cur_vals else None,
            "max": mib(max(cur_vals, default=0)),
        },
        "peak_anon_mb": mib(peak_anon),
        "peak_current_mb": mib(peak_cur),
        "cgroup_memory_peak_mb": mib(read("memory.peak") or 0),
        "requests": {
            "count": len(reqs),
            "codes": codes,
            "time_p50_s": pct(times, 0.50),
            "time_p95_s": pct(times, 0.95),
            "time_max_s": times[-1] if times else None,
        },
        "disk": {
            "image_bytes": image_size,
            "volume_bytes": volume_bytes,
            "host_avail_bytes_after_prune": df_avail,
        },
        "memory_events": events,
        "oom": bool(events.get("oom_kill", 0) or events.get("oom", 0)),
    },
    "docker_system_df_before": df_json("system-df-before.txt"),
    "docker_system_df_after": df_json("system-df-after.txt"),
    "raw_dir": d,
}

out = os.path.join(d, "run.json")
with open(out, "w", encoding="utf-8") as f:
    json.dump(record, f, indent=2, sort_keys=False)
    f.write("\n")
print(json.dumps({k: record["metrics"][k] for k in ("idle_anon_mb", "peak_anon_mb", "peak_current_mb", "oom")}, indent=2))
print("wrote", out)
PY

log "done: $RUN_DIR/run.json"
