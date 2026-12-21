#!/usr/bin/env bash
# restic-backup.sh - full-server backup to an SFTP repository with restic.
#
# Needs restic 0.17 or newer (--stdin-from-command, --retry-lock).
#
# What it does, in order:
#   1. refuses to run if a listed filesystem is not mounted, or a local
#      filesystem is mounted but not listed
#   2. backs up every path in BACKUP_PATHS, one filesystem each
#   3. streams optional database dumps straight into restic
#   4. tags the run "complete" only when everything succeeded
#   5. applies retention to complete snapshots only
#   6. prunes and verifies part of the repository once a week
#
# Per-host settings live in /etc/restic-backup/:
#   config    shell snippet, see the example below
#   excludes  one exclude pattern per line (restic --exclude-file format)
#   password  repository password, mode 600, owned by root
#
# Example /etc/restic-backup/config:
#   HOST_TAG="web01"
#   RESTIC_REPOSITORY="sftp:backup.example.net:backups/web01"
#   BACKUP_PATHS=(/ /boot /boot/efi /var)     # mount points, each must be mounted
#   IGNORE_MOUNTS=(/mnt/scratch)              # local mounts you chose not to back up
#   MIN_FREE_MB=500                           # abort if the cache filesystem has less
#   db_dumps() {                              # optional; one snapshot per call
#     dump app-db docker exec app-db pg_dump -U app app
#   }
#
# Usage: restic-backup.sh [daily|maintenance]
set -euo pipefail

CONF_DIR=/etc/restic-backup
STATE_DIR=/var/lib/restic-backup
LOG_FILE=/var/log/restic-backup.log
MODE=${1:-daily}
MAINT_EVERY=$((7 * 86400))
RUN_ID=$(date +%s)
REPO_READY=""

mkdir -p "$STATE_DIR"
exec > >(tee -a "$LOG_FILE") 2>&1
log() { echo "$(date -Is) $*"; }

# Only one run at a time. A second instance logs and leaves the status alone.
exec 9>/run/restic-backup.lock
if ! flock -n 9; then
  log "another run is active, skipped"
  exit 0
fi

# Status file format: "OK|WARN|FAIL <epoch> message". Contains no secrets.
STATUS_WRITTEN=""
status() {
  STATUS_WRITTEN=1
  echo "$1 $(date +%s) ${*:2}" >"$STATE_DIR/status.tmp"
  chmod 644 "$STATE_DIR/status.tmp"
  mv -f "$STATE_DIR/status.tmp" "$STATE_DIR/status"
}
fail() {
  log "FAIL $*"
  # Snapshots already written by this run must never count as complete.
  if [ -n "$REPO_READY" ]; then
    "${RESTIC[@]}" tag --add partial --tag "run-$RUN_ID" --host "$HOST_TAG" >/dev/null 2>&1 || true
  fi
  status FAIL "$*"
  exit 1
}

# Any exit that did not write a status (a typo in the config, a failing command
# under set -e) must still leave FAIL behind, never an older OK.
trap 'rc=$?; if [ "$rc" -ne 0 ] && [ -z "$STATUS_WRITTEN" ]; then status FAIL "unexpected error, exit code $rc"; fi' EXIT

for f in config excludes password; do
  [ -s "$CONF_DIR/$f" ] || fail "missing $CONF_DIR/$f"
done
# shellcheck source=/dev/null
. "$CONF_DIR/config" || fail "cannot load $CONF_DIR/config"
[ -n "${HOST_TAG:-}" ] || fail "HOST_TAG not set in config"
[ -n "${RESTIC_REPOSITORY:-}" ] || fail "RESTIC_REPOSITORY not set in config"
[ "${#BACKUP_PATHS[@]}" -gt 0 ] || fail "BACKUP_PATHS is empty in config"
MIN_FREE_MB=${MIN_FREE_MB:-500}
IGNORE_MOUNTS=("${IGNORE_MOUNTS[@]:-}")

export RESTIC_REPOSITORY
export RESTIC_PASSWORD_FILE="$CONF_DIR/password"
export RESTIC_CACHE_DIR=/var/cache/restic
RESTIC=(restic --retry-lock 5m)
command -v restic >/dev/null || fail "restic binary not found"

# Disk check first: the local cache must not fill the root filesystem.
mkdir -p "$RESTIC_CACHE_DIR"
free_mb=$(df --output=avail -BM "$RESTIC_CACHE_DIR" | tail -n 1 | tr -dc '0-9')
[ "$free_mb" -ge "$MIN_FREE_MB" ] || fail "only ${free_mb} MB free, need ${MIN_FREE_MB}"

# Mount check, part 1: every expected mount point must be mounted right now.
# Otherwise restic would back up an empty directory on the root disk and the
# run would look successful while the real volume is missing.
missing=""
for p in "${BACKUP_PATHS[@]}"; do
  mountpoint -q -- "$p" || missing="$missing $p"
done
[ -z "$missing" ] || fail "expected mount points not mounted:$missing"

# Mount check, part 2: each path in BACKUP_PATHS is saved with --one-file-system,
# so a filesystem that is not listed would be skipped silently. Fail instead.
log "mount inventory:"
findmnt -rn -o TARGET,FSTYPE,SOURCE | sed 's/^/    /'
unlisted=""
while read -r target fstype; do
  case "$fstype" in ext2 | ext3 | ext4 | xfs | btrfs | vfat | zfs | f2fs) ;; *) continue ;; esac
  listed=""
  for p in "${BACKUP_PATHS[@]}" "${IGNORE_MOUNTS[@]}"; do
    [ "$p" = "$target" ] && listed=1
  done
  [ -n "$listed" ] || unlisted="$unlisted $target"
done < <(findmnt -rn -o TARGET,FSTYPE)
[ -z "$unlisted" ] || fail "local filesystems neither backed up nor ignored:$unlisted"

log "=== start ($MODE) host=$HOST_TAG run=$RUN_ID"
REPO_READY=1
WARN=""

# 1. Files. Exit code 3 means the snapshot was saved but some files could not
#    be read (usually temporary files that vanished). That is a warning.
set +e
"${RESTIC[@]}" backup "${BACKUP_PATHS[@]}" --one-file-system --exclude-caches \
  --exclude-file="$CONF_DIR/excludes" --tag files --tag "run-$RUN_ID" --host "$HOST_TAG"
rc=$?
set -e
case $rc in
  0) log "files OK" ;;
  3) log "files WARN: some files unreadable, snapshot saved"; WARN="files-partial" ;;
  *) fail "files backup exit code $rc" ;;
esac

# 2. Database dumps, streamed so no dump file touches the disk. restic checks
#    the command's exit code: a failing dump fails the backup and saves no snapshot.
dump() {
  local name=$1
  shift
  "${RESTIC[@]}" backup --host "$HOST_TAG" --tag db --tag "$name" --tag "run-$RUN_ID" \
    --stdin-filename "db/$name.sql" --stdin-from-command -- "$@" \
    || fail "db dump $name"
  log "db $name OK"
}
if declare -F db_dumps >/dev/null; then db_dumps; fi

# 3. Mark the run. Only snapshots tagged "complete" are used for retention
#    and for restores. Partial ones get their own tag and a bounded life.
REPO_READY=""
if [ -z "$WARN" ]; then
  "${RESTIC[@]}" tag --add complete --tag "run-$RUN_ID" --host "$HOST_TAG" >/dev/null || fail "tag complete"
else
  "${RESTIC[@]}" tag --add partial --tag "run-$RUN_ID" --host "$HOST_TAG" >/dev/null || fail "tag partial"
fi

# 4. Retention: 7 daily, 4 weekly, 6 monthly, per host and path, complete snapshots only.
"${RESTIC[@]}" forget --host "$HOST_TAG" --tag complete --group-by host,paths \
  --keep-daily 7 --keep-weekly 4 --keep-monthly 6 >/dev/null || fail "forget complete"
# keep-within is relative to the newest partial snapshot, so use a count: the two newest
# partial snapshots per path stay for diagnosis, older ones go.
"${RESTIC[@]}" forget --host "$HOST_TAG" --tag partial --group-by host,paths --keep-last 2 >/dev/null || fail "forget partial"
log "forget OK"

# 5. Weekly maintenance: prune and verify a random 5 percent of the data.
#    Runs when the last one is older than seven days, so a missed night catches up.
last_m=$(cat "$STATE_DIR/last-maintenance" 2>/dev/null || echo 0)
if [ "$MODE" = maintenance ] || [ $(($(date +%s) - last_m)) -ge "$MAINT_EVERY" ]; then
  "${RESTIC[@]}" prune --max-unused 10% || fail "prune"
  "${RESTIC[@]}" check --read-data-subset=5% || fail "check"
  date +%s >"$STATE_DIR/last-maintenance"
  log "maintenance OK"
fi

if [ -n "$WARN" ]; then
  status WARN "$WARN"
else
  status OK "complete run-$RUN_ID"
  date +%s >"$STATE_DIR/last-success"
  chmod 644 "$STATE_DIR/last-success"
fi
log "=== done host=$HOST_TAG ${WARN:+($WARN)}"
