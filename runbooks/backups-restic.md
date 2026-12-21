# Encrypted off-site backups with restic

Goal: any server can be rebuilt from an encrypted copy that lives somewhere else, without paying for provider-level snapshots on every host. restic gives deduplicated, encrypted, versioned backups over SFTP. This runbook covers one host talking to one SFTP storage host, `backup.example.net`.

Application-level dumps (for example a nightly database export) can live next to this. The restic copy is the whole-server safety net.

## 1. Install restic

Use the same pinned version on every host so behaviour and repository format match. Version 0.17 or newer is required for `--stdin-from-command`.

```bash
# download a release binary, verify its checksum against the published SHA256SUMS, then:
install -m 755 restic /usr/local/bin/restic
restic version
```

Distribution packages are often old. A pinned binary is easier to reason about.

## 2. SSH access to the storage host

Create a dedicated key for backups only and an SSH alias for it.

```bash
ssh-keygen -t ed25519 -N "" -C "<host>-backup" -f /root/.ssh/backup_ed25519
```

```text
# /root/.ssh/config
Host backup
    HostName backup.example.net
    Port 23
    User backup-user
    IdentityFile /root/.ssh/backup_ed25519
    BatchMode yes
    ServerAliveInterval 60
```

Authorize the public key on the storage host. Append to `authorized_keys`, never overwrite it, and compare line counts before and after.

## 3. Initialise the repository and handle the password

```bash
install -d -m 700 /etc/restic-backup
umask 077
openssl rand -base64 36 > /etc/restic-backup/password     # <RESTIC_PASSWORD_FILE>
export RESTIC_PASSWORD_FILE=/etc/restic-backup/password
restic -r sftp:backup:backups/<host> init
```

Rules for the password:

- It lives in a root-only file on the host (mode 600) and in your password manager. Both, always.
- Without the password the repository is unreadable. Losing it means losing the backups.
- Never pass it on the command line or through an environment variable that ends up in shell history.
- Use one repository and one password per host, so one leak does not expose every host.

## 4. What to include and exclude

Start with an inventory of what is mounted. `--one-file-system` keeps restic from crossing into network mounts and pseudo filesystems, but it also skips every separately mounted local filesystem such as `/var`, `/home`, `/boot` or a data volume.

```bash
findmnt -rn -o TARGET,FSTYPE,SOURCE
```

List every local filesystem you want in `BACKUP_PATHS` in the config (step 5). The script saves each listed path on its own filesystem and refuses to run when it finds a mounted local filesystem that is neither listed nor named in `IGNORE_MOUNTS`. A new volume then fails loudly the first night instead of staying unprotected. Exclude what is volatile or rebuildable.

```text
# /etc/restic-backup/excludes
/proc
/sys
/dev
/run
/tmp
/var/tmp
/swapfile
/var/cache/restic
/var/cache/apt/archives
/root/.cache
```

Never copy live database files. Exclude their data directories and stream a consistent dump instead.

```bash
# inside db_dumps() in /etc/restic-backup/config, via the dump helper of restic-backup.sh
dump app-db docker exec app-db pg_dump -U app app
```

The published script streams dump commands only and does not handle SQLite itself. Recommended approach for SQLite, to be added by you: take an online copy with `.backup`, run `pragma integrity_check`, then store the copy.

## 5. Install the script and the timer

```bash
install -m 755 scripts/restic-backup.sh /usr/local/sbin/restic-backup.sh
cat > /etc/restic-backup/config <<'EOF'
HOST_TAG="<host>"
RESTIC_REPOSITORY="sftp:backup:backups/<host>"
BACKUP_PATHS=(/ /boot /boot/efi)      # from the findmnt inventory
IGNORE_MOUNTS=()
EOF
cp systemd/restic-backup.service systemd/restic-backup.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now restic-backup.timer
systemctl list-timers restic-backup.timer
```

Installing the unit files alone does nothing. The `enable --now` is the step people forget, so confirm with `systemctl is-enabled restic-backup.timer` and `list-timers`.

Run it once by hand and read the log before trusting the schedule.

```bash
/usr/local/sbin/restic-backup.sh daily
restic -r sftp:backup:backups/<host> snapshots
restic -r sftp:backup:backups/<host> stats
```

## 6. Complete snapshots and retention

Each run adds a unique `run-<epoch>` tag to everything it writes. When all steps succeed, the script adds the tag `complete` to those snapshots. A run that ended with unreadable files gets `partial` instead, and a run that failed midway marks what it wrote as `partial` too. A failing dump command makes restic save no snapshot at all.

Retention and restores use only complete snapshots:

```bash
restic forget --host <host> --tag complete --group-by host,paths --keep-daily 7 --keep-weekly 4 --keep-monthly 6
restic forget --host <host> --tag partial --group-by host,paths --keep-last 2
restic restore latest --tag files,complete --target <dir>
```

A partial snapshot therefore never counts towards the kept set, never wins `latest`, and only the two newest per path are kept for diagnosis. A time-based rule such as `--keep-within` is relative to the newest matching snapshot, so a lone partial would never expire. In restic, `--tag a,b` means a AND b, repeated `--tag` flags mean OR.

Space is reclaimed by `restic prune`, which the script runs weekly with `--max-unused 10%`, followed by a random 5 percent `check`. It runs when the last maintenance is over seven days old, so a missed night catches up.

## 7. Monitoring

The script writes two small files into `/var/lib/restic-backup/`.

| File | Content |
|---|---|
| `status` | `OK`, `WARN` or `FAIL`, an epoch timestamp and a short message |
| `last-success` | Epoch of the last complete run, touched only on a full OK |

Alert on the age of `last-success`, not on the absence of an error mail. A timer that never fires produces no error at all. `scripts/restic-check.sh` turns the files into exit codes for cron, Nagios-style checks or an agent item.

Suggested alerts: no complete backup for 36 hours, status `FAIL`, status `WARN` for more than a day, status file unreadable for two hours.

## 8. Things that go wrong

- Cron-style files with group-writable mode are ignored by cron. Systemd timers avoid that class of problem.
- A restored clone must not run the backup job under the original host name. See `restore-drill.md`.
- A full local disk breaks the run before restic starts. The script checks free space first, see `disk-space.md`.
- Keep a second copy somewhere that does not share the account or provider with the first, if the data matters enough.
