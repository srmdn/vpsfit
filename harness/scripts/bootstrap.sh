#!/usr/bin/env bash
# vpsfit calibration bootstrap — Ubuntu 24.04, run as root.
# Installs Docker from the distro, verifies cgroup v2 + swap off, self-tests
# the 1 GB memory cap. Does not pull app images; fixtures do that.
set -euo pipefail

CALIB_DIR="${CALIB_DIR:-/opt/calib}"
log() { printf '[bootstrap] %s\n' "$*"; }

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }

log "cgroup v2"
if [ "$(stat -fc %T /sys/fs/cgroup)" != "cgroup2fs" ]; then
  echo "not cgroup v2" >&2
  exit 1
fi

log "disable swap"
swapoff -a || true
if grep -qE '^[^#].*[[:space:]]swap[[:space:]]' /etc/fstab; then
  cp /etc/fstab "/etc/fstab.vpsfit-backup-$(date +%s)"
  sed -i -E 's|^([^#].*[[:space:]]swap[[:space:]].*)$|#\1|' /etc/fstab
fi
grep -q '^vm.swappiness' /etc/sysctl.conf 2>/dev/null || echo 'vm.swappiness=0' >> /etc/sysctl.conf
sysctl -q -p
if swapon --show | grep -q .; then
  echo "swap still active" >&2
  exit 1
fi

log "install packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq docker.io sqlite3 curl jq python3 ca-certificates

log "start docker"
systemctl enable --now docker
docker version >/dev/null
systemctl is-active --quiet docker

log "prepare directories"
mkdir -p "$CALIB_DIR/out" "$CALIB_DIR/data"

log "verify memory cap (memory.max / memory.swap.max)"
docker pull -q alpine:3.20 >/dev/null
CAP=$(docker run --rm --memory=1g --memory-swap=1g alpine:3.20 \
  sh -c 'cat /sys/fs/cgroup/memory.max; cat /sys/fs/cgroup/memory.swap.max')
MEM=$(printf '%s\n' "$CAP" | sed -n 1p)
SWP=$(printf '%s\n' "$CAP" | sed -n 2p)
log "memory.max=$MEM memory.swap.max=$SWP"
if [ "$MEM" != "1073741824" ]; then
  echo "unexpected memory.max" >&2
  exit 1
fi
if [ "$SWP" != "0" ]; then
  echo "container swap is not zero" >&2
  exit 1
fi

log "host profile"
{
  hostname
  nproc
  uname -r
  grep -E '^(NAME|VERSION_ID)=' /etc/os-release || true
  awk '/^MemTotal:/{printf "MemTotal_kB %s\n", $2}' /proc/meminfo
  docker version --format 'docker {{.Server.Version}}'
} | tee "$CALIB_DIR/out/host-profile.txt"

log "ok"
