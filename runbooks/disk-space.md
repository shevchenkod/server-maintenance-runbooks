# Disk space

A full disk turns a routine job into an outage. Mail servers reject incoming mail, databases stop accepting writes, containers fail health checks. Check before you write anything large, and clean up after you finish.

## Before any backup, dump or download

1. Free space on the target filesystem: `df -h <target>`.
2. Estimate the size of what you will write: `du -sh <data dir>`, or the database size from the database itself.
3. Proceed only if free space is at least twice the estimate and the live service keeps its headroom.
4. If not, back up only what the change touches, write to another disk or another host, or stream the dump straight to the remote side without a local file.

Put the check on the first line of every backup script so it cannot be skipped.

```bash
need_mb=$1
avail_mb=$(df --output=avail -BM /var/backups | tail -n 1 | tr -dc '0-9')
[ "$avail_mb" -ge $((need_mb * 2)) ] || { echo "not enough space: ${avail_mb} MB"; exit 1; }
```

Check inodes as well. A filesystem can be full of tiny files with plenty of bytes left: `df -i`.

## Where the space usually goes

```bash
du -xh --max-depth=1 / 2>/dev/null | sort -h | tail -n 15
journalctl --disk-usage
docker system df 2>/dev/null
ls -lh /var/log | sort -k5 -h | tail
apt-get clean --dry-run >/dev/null; du -sh /var/cache/apt
dpkg -l 'linux-image-*' | awk '/^ii/ {print $2, $3}'
```

Typical large items:

- container logs without rotation
- the systemd journal with no size cap
- old kernels after many upgrades
- unused container images and build cache
- orphaned container volumes, often hundreds of MB each
- local copies of backups and dumps nobody deleted
- files inside web roots, such as `backup.zip`, which are also a security problem

## Safe cleanup, in order

| Step | Command | Note |
|---|---|---|
| Old kernels | `apt-get purge <old image>` then `apt-get autoremove --purge` | only after booting the new one |
| Package cache | `apt-get clean` | always safe |
| Journal | `journalctl --vacuum-size=150M` | then set `SystemMaxUse` permanently |
| Rotated logs | `find /var/log -name '*.gz' -mtime +14 -delete` | adjust age to your needs |
| Dangling images | `docker image prune -f` | does not touch tagged images |
| Build cache | `docker builder prune -af` | rebuilds will be slower once |
| Old backup files | delete by explicit path | after confirming a newer verified copy exists |

Be careful with `docker image prune -a` and `docker volume prune`. Rollback tags and anonymous volumes may hold things you still need. Identify a volume by its contents before removing it.

## Prevent it

Cap container logs in the engine configuration:

```json
{ "log-driver": "json-file", "log-opts": { "max-size": "50m", "max-file": "3" } }
```

Validate the file before restarting the engine: `dockerd --validate --config-file /etc/docker/daemon.json`. An invalid file stops the engine from starting.

Cap the journal:

```ini
# /etc/systemd/journald.conf.d/00-size.conf
[Journal]
SystemMaxUse=150M
MaxRetentionSec=1month
```

Alert at 80 percent used on `/` and `/var`, not at 98. Record disk before and after each maintenance round in the report.
