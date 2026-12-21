# Linux Server Maintenance Runbooks

Encrypted off-site backups, restore drills and a calm monthly patching routine for a small fleet of Linux servers.

[![CI](https://img.shields.io/github/actions/workflow/status/shevchenkod/server-maintenance-runbooks/ci.yml?branch=main&label=CI)](https://github.com/shevchenkod/server-maintenance-runbooks/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

## What this is

Runbooks and small shell scripts from running about a dozen Linux VPS and hypervisor-hosted VMs by hand and by cron. They cover encrypted off-site backups with restic, restore drills, monthly patching with a pre-flight checklist, snapshots, safe reboots, and the rules that came out of real incidents.

It is a set of short documents you can read in one sitting, and three scripts you can read before you run. Each runbook is 150 lines or less.

**Contents:** [Field results](#field-results) · [Architecture](#architecture) · [Maintenance cycle](#the-maintenance-cycle) · [What is inside](#what-is-inside) · [Example output](#example-preflight-output) · [Principles](#principles) · [How to use](#how-to-use-the-runbooks) · [Target environment](#target-environment) · [Checks](#checks)

## Field results

These runbooks are a cleaned-up version of the ones used on six production Linux servers. Results from the drills run there in December 2026:

| Drill | What was done | Result |
|---|---|---|
| Full recovery onto an empty VM | Whole-server restic snapshot restored to a fresh cloud VM, bootloader regenerated in chroot | 2.2 GiB restored in 21 s, VM booted, application health check returned 200 |
| Database restore | Encrypted final backup of a retired application decrypted and unpacked, SQL dump restored into a temporary database | 23 tables, row counts identical to the live database; temporary copy dropped |
| Nightly backups | systemd timer on every host, complete-run tag, retention 7 daily, 4 weekly, 6 monthly; integrity check of 5% of data weekly | Backup status of all six hosts collected by monitoring, with alerts on a stale or failed run |
| Independent review | Scripts reviewed before rollout | 4 defects fixed in the production version: retention no longer counts a partial run as a complete one, SQLite copied with `.backup` (not in the published script, see the runbook), missed weekly maintenance catches up, lock and status files |

## Architecture

```mermaid
flowchart LR
    subgraph Fleet["Servers"]
        H1["host-a<br/>restic + timer"]
        H2["host-b<br/>restic + timer"]
        H3["host-c<br/>restic + timer"]
    end
    SFTP[("backup.example.net<br/>encrypted repos")]
    DRILL["Restore drill<br/>file, DB, full boot"]
    MON["Monitoring<br/>last-success age"]

    H1 -->|"SFTP, encrypted"| SFTP
    H2 -->|"SFTP, encrypted"| SFTP
    H3 -->|"SFTP, encrypted"| SFTP
    SFTP -->|"restore"| DRILL
    H1 -.->|"status files"| MON
    H2 -.-> MON
    H3 -.-> MON
```

Each host has its own repository and password. The restore drill proves that what is stored on the storage host can rebuild a server. Monitoring watches the age of the last complete run, not the absence of errors.

## The maintenance cycle

```mermaid
flowchart TD
    A[Preflight: disk, reboot flag, failed units] --> B{Enough free disk?}
    B -- no --> C[Free space or back up only what changes]
    C --> B
    B -- yes --> D[Backup verified, snapshot if risky]
    D --> E[Patch and update]
    E --> F[Reboot onto the new kernel]
    F --> G[Verify: services, ports, app health]
    G --> H{All checks pass?}
    H -- no --> I[Rollback or fix forward]
    I --> G
    H -- yes --> J[Delete snapshot, clean old kernels and images]
    J --> K[Record what changed and what is left]
```

## What is inside

| Path | Purpose |
|---|---|
| [`runbooks/backups-restic.md`](runbooks/backups-restic.md) | Encrypted off-site backups with restic over SFTP, systemd timer, retention, monitoring |
| [`runbooks/restore-drill.md`](runbooks/restore-drill.md) | Proving that a backup restores: file level, database level, full recovery onto an empty disk |
| [`runbooks/monthly-patching.md`](runbooks/monthly-patching.md) | Pre-flight, order of work, verification, rollback |
| [`runbooks/snapshots.md`](runbooks/snapshots.md) | When a snapshot is worth taking and when to delete it |
| [`runbooks/reboot-and-network-changes.md`](runbooks/reboot-and-network-changes.md) | Safe reboot order, testing network and boot changes |
| [`runbooks/disk-space.md`](runbooks/disk-space.md) | Checking and reclaiming disk before and after the work |
| [`runbooks/incident-lessons.md`](runbooks/incident-lessons.md) | Twelve lessons, each with a rule, what happened and why |
| [`scripts/restic-backup.sh`](scripts/restic-backup.sh) | Backup, dumps, complete-tagging, retention and weekly maintenance |
| [`scripts/restic-check.sh`](scripts/restic-check.sh) | Reads the status files and answers whether the last backup is recent and good |
| [`scripts/preflight.sh`](scripts/preflight.sh) | Read-only checks: disk, pending reboot, failed units, pending updates |
| [`systemd/`](systemd/) | Example service and timer for the backup script |
| [`.github/workflows/ci.yml`](.github/workflows/ci.yml) | bash -n, shellcheck, markdownlint, gitleaks |

## Example preflight output

Illustrative output of `scripts/preflight.sh` on a host that needs a look before the window:

```text
== host: web01 | kernel: 6.8.0-45-generic | uptime: up 41 days
[ok]   / 46% free (18211 MB)
[WARN] /var has 14% free (2310 MB), minimum is 20%
[WARN] reboot already pending (linux-image-6.8.0-45-generic), decide on it before adding changes
[ok]   no failed units
[ok]   pending updates: 23 (security: 6); run apt-get update first for fresh numbers
[ok]   memory available 1210 MB, load 0.21 on 2 cores
== 2 item(s) need attention before you start
```

Exit code 0 means clear, 1 means findings, 2 means a check could not run. A check that cannot run is never treated as a pass.

## Principles

- Look before you touch. Every change starts with a read-only check of disk, load, failed units and pending reboots.
- Verify file restores monthly and rehearse a full recovery twice a year.
- Keep a way back, keep it short-lived, and remove it when the checks pass.
- Change one thing at a time on production and verify it with evidence, not with "looks fine".
- Anything that can fail silently gets a timestamp that something else watches.
- Write the lesson down as a rule the next person can follow without the story.

## How to use the runbooks

1. Read [`incident-lessons.md`](runbooks/incident-lessons.md) first. It is short and explains why the other documents are strict about order.
2. Set up backups with [`backups-restic.md`](runbooks/backups-restic.md), then do one restore drill from [`restore-drill.md`](runbooks/restore-drill.md) before relying on them.
3. Before each patch window, run `scripts/preflight.sh` on every host and read its output. Treat a non-zero exit as a stop sign.
4. Follow [`monthly-patching.md`](runbooks/monthly-patching.md) host by host. Use [`snapshots.md`](runbooks/snapshots.md) and [`reboot-and-network-changes.md`](runbooks/reboot-and-network-changes.md) when the change is risky.
5. Put [`scripts/restic-check.sh`](scripts/restic-check.sh) behind your monitoring so a missed backup becomes an alert.

### Placeholders

All names are examples. Replace them before use.

| Placeholder | Meaning |
|---|---|
| `backup.example.net` | SFTP storage host that holds the restic repositories |
| `203.0.113.0/24` | Documentation range used for public addresses |
| `example.com` | Any domain name |
| `<RESTIC_PASSWORD_FILE>` | Root-only file that holds the repository password |
| `<host>` | Short name of the server, used in repository paths and tags |

## Target environment

Written for Ubuntu 22.04 and 24.04 with systemd, bash 4 or newer, and restic 0.17 or newer. The 0.17 floor comes from `backup --stdin-from-command`, which the database dump step relies on. The scripts are linted and syntax-checked in CI on every push. CI does not run the backup and restore flow end to end; the [field results](#field-results) come from the production setup these files were derived from. Run your own drill on a throwaway VM before you trust it with your data.

## Safety notes

- Read a script before you run it as root.
- Do not store repository passwords in a git repository, a ticket or a chat. A password manager plus a root-only file on the host is enough.
- Backups on the same provider account as the server share its fate. Keep at least one copy elsewhere if the data matters.

## Checks

```bash
for f in scripts/*.sh; do bash -n "$f"; done
shellcheck scripts/*.sh
npx markdownlint-cli2 "**/*.md"
gitleaks dir . --no-banner
```

The same four checks run in `.github/workflows/ci.yml`.

## License

MIT, see [`LICENSE`](LICENSE).
