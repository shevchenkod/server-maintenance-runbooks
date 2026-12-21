#!/usr/bin/env bash
# restic-check.sh - answer "is the last backup recent and good?" from the
# status files written by restic-backup.sh. Safe to run from cron or from a
# monitoring agent. Exit codes: 0 fine, 1 warning, 2 failed, too old or dated
# in the future (clock problem), 3 status unreadable.
#
# Usage: restic-check.sh [max_age_hours]     (default 36)
#
# Optional deep check (reads data from the repository, needs the password):
#   RESTIC_DEEP=1 RESTIC_REPOSITORY=sftp:backup.example.net:backups/<host> \
#   RESTIC_PASSWORD_FILE=<RESTIC_PASSWORD_FILE> restic-check.sh
set -euo pipefail

STATE_DIR=/var/lib/restic-backup
MAX_AGE_H=${1:-36}
now=$(date +%s)

if [ ! -r "$STATE_DIR/status" ] || [ ! -r "$STATE_DIR/last-success" ]; then
  echo "UNKNOWN status files not readable in $STATE_DIR"
  exit 3
fi

read -r state status_ts message <"$STATE_DIR/status" || true
last_ok=$(cat "$STATE_DIR/last-success")
case "$last_ok" in '' | *[!0-9]*) echo "UNKNOWN last-success is not an epoch"; exit 3 ;; esac

# A timestamp ahead of this host's clock proves nothing about freshness. Allow a
# few minutes of clock skew, treat anything beyond that as a failure.
SKEW_S=300
if [ "$last_ok" -gt $((now + SKEW_S)) ]; then
  echo "CRITICAL last-success is in the future ($((last_ok - now)) s ahead), clock or status file wrong"
  exit 2
fi
case "${status_ts:-}" in
  '' | *[!0-9]*) ;;
  *)
    if [ "$status_ts" -gt $((now + SKEW_S)) ]; then
      echo "CRITICAL status timestamp is in the future ($((status_ts - now)) s ahead), clock or status file wrong"
      exit 2
    fi
    ;;
esac

# Compare in seconds: no rounding, so the limit fires exactly at MAX_AGE_H hours.
age_s=$((now - last_ok))
max_s=$((MAX_AGE_H * 3600))

echo "last status: ${state:-?} (${message:-no message}), last full success $((age_s / 60)) min ago"

if [ "$age_s" -gt "$max_s" ]; then
  echo "CRITICAL no complete backup for more than ${MAX_AGE_H} h"
  exit 2
fi
case "${state:-}" in
  OK) code=0 ;;
  WARN) code=1 ;;
  *) echo "CRITICAL last run reported ${state:-nothing}"; exit 2 ;;
esac

if [ "${RESTIC_DEEP:-0}" = 1 ]; then
  : "${RESTIC_REPOSITORY:?set RESTIC_REPOSITORY for the deep check}"
  : "${RESTIC_PASSWORD_FILE:?set RESTIC_PASSWORD_FILE for the deep check}"
  export RESTIC_REPOSITORY RESTIC_PASSWORD_FILE
  restic snapshots --latest 1 --tag complete --compact
  restic check --read-data-subset=2% || { echo "CRITICAL restic check failed"; exit 2; }
fi

exit "$code"
