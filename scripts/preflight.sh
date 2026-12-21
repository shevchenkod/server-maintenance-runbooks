#!/usr/bin/env bash
# preflight.sh - read-only checks before a maintenance window (Debian/Ubuntu).
# Changes nothing. Exit code 0 means clear, 1 means something needs a look,
# 2 means a check itself could not run. A check that cannot run is never
# treated as a pass. Run it over SSH:
#   ssh root@203.0.113.10 'bash -s' < preflight.sh
#
# Environment overrides:
#   DISK_MIN_PCT_FREE   minimum free percent on / and /var (default 20)
#   BACKUP_PATHS        space-separated paths that a backup will write to
#   NEED_MB             estimated size of the planned backup in MB (default 0)
set -euo pipefail

DISK_MIN_PCT_FREE=${DISK_MIN_PCT_FREE:-20}
NEED_MB=${NEED_MB:-0}
problems=0
errors=0

# An unexpected error must be loud, not a silent "clear to proceed".
trap 'echo "[ERROR] preflight aborted at line $LINENO, result is NOT a pass" >&2; exit 2' ERR

note() { echo "[ok]   $*"; }
warn() { echo "[WARN] $*"; problems=$((problems + 1)); }
# A check that could not run is an error (exit 2), never a pass and never just a finding.
err() { echo "[ERROR] $*"; errors=$((errors + 1)); }

echo "== host: $(hostname) | kernel: $(uname -r) | uptime: $(uptime -p)"

# 1. Free disk and inodes on the filesystems that matter.
# shellcheck disable=SC2086
for mp in / /var ${BACKUP_PATHS:-}; do
  if [ ! -d "$mp" ]; then
    warn "$mp does not exist (listed as a backup or system path)"
    continue
  fi
  used=$(df --output=pcent "$mp" | tail -n 1 | tr -dc '0-9')
  free_pct=$((100 - used))
  avail_mb=$(df --output=avail -BM "$mp" | tail -n 1 | tr -dc '0-9')
  inode_used=$(df --output=ipcent "$mp" | tail -n 1 | tr -dc '0-9')
  if [ "$free_pct" -lt "$DISK_MIN_PCT_FREE" ]; then
    warn "$mp has ${free_pct}% free (${avail_mb} MB), minimum is ${DISK_MIN_PCT_FREE}%"
  elif [ "$NEED_MB" -gt 0 ] && [ "$avail_mb" -lt $((NEED_MB * 2)) ]; then
    warn "$mp has ${avail_mb} MB free, a ${NEED_MB} MB backup needs twice that"
  else
    note "$mp ${free_pct}% free (${avail_mb} MB)"
  fi
  # Filesystems without inode counts (btrfs, xfs dynamic) report "-": skipped.
  if [ -n "$inode_used" ] && [ "$inode_used" -ge 90 ]; then
    warn "$mp inode usage ${inode_used}%"
  fi
done

# 2. Pending reboot, including which packages asked for it.
if [ -f /var/run/reboot-required ]; then
  pkgs=$(tr '\n' ' ' </var/run/reboot-required.pkgs 2>/dev/null || true)
  warn "reboot already pending (${pkgs:-unknown packages}), decide on it before adding changes"
else
  note "no reboot pending"
fi

# 3. Failed systemd units: record the baseline so you can compare afterwards.
if ! command -v systemctl >/dev/null; then
  err "systemctl not found, cannot check units"
elif ! failed=$(systemctl --failed --no-legend --plain 2>&1); then
  err "systemctl --failed did not run: ${failed}"
elif [ -n "$failed" ]; then
  warn "failed units: $(echo "$failed" | awk '{print $1}' | tr '\n' ' ')"
else
  note "no failed units"
fi

# 4. Pending updates, simulated the way the upgrade will run (dist-upgrade
#    also counts packages that need new dependencies). Security ones separately.
if ! command -v apt-get >/dev/null; then
  err "apt-get not found, cannot count updates"
elif ! sim=$(apt-get -s dist-upgrade 2>&1); then
  err "apt-get -s dist-upgrade failed: $(echo "$sim" | tail -n 1)"
else
  total=$(echo "$sim" | grep -c '^Inst ' || true)
  secure=$(echo "$sim" | grep '^Inst ' | grep -c -i security || true)
  note "pending updates: ${total} (security: ${secure}); run apt-get update first for fresh numbers"
fi

# 5. Memory and load, so a heavy job is not started on a struggling host.
avail_mem=$(awk '/MemAvailable/ {printf "%d", $2 / 1024}' /proc/meminfo)
load1=$(cut -d' ' -f1 /proc/loadavg)
cores=$(nproc)
note "memory available ${avail_mem} MB, load ${load1} on ${cores} cores"

# 6. Snapshots and old rollback files are listed by hand: see runbooks/snapshots.md.

if [ "$errors" -gt 0 ]; then
  echo "== ${errors} check(s) could not run, the result is NOT a pass"
  exit 2
fi
if [ "$problems" -gt 0 ]; then
  echo "== ${problems} item(s) need attention before you start"
  exit 1
fi
echo "== clear to proceed"
