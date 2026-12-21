# Snapshots

A snapshot is a short-lived rollback point, not a backup. It is cheap to create and easy to forget, and forgotten snapshots bill every month.

## When to take one

Take a snapshot before a change that is hard to undo by hand:

- a kernel or bootloader change, a major distribution upgrade
- a container engine upgrade on a host with many containers
- a storage, partition or filesystem change
- a database or mail stack major version update
- anything you cannot reverse with a config file copy

Do not take one for a routine package update on a host with a verified restic backup, or for a config edit you can restore from a `.bak` file.

## How to take one

Cloud VPS: use the provider API or console. Give it a name that says what it is for and when.

```text
<host>-PRE-maintenance-YYYY-MM-DD
```

Hypervisor VM: snapshot without memory, and quiesce the guest if the tools are installed. Snapshot creation is usually seconds.

Wait until the snapshot reports as available before you touch the host. A snapshot that is still being written is not a rollback.

## Use it only for this session

The snapshot protects the work in progress. Once the post-change checks pass, and after the reboot if there was one, delete it.

1. Run the checks from `monthly-patching.md`, section 5.
2. Delete today's snapshot.
3. List every snapshot in the project or datastore and report what remains.
4. Delete anything that has no named reason to exist.

Small on-box backup files, for example a config copy or a database dump taken before the change, may stay about a week. They cost nothing and make small rollbacks quick.

## Why long-lived snapshots hurt

- Cloud snapshots are billed by size per month. A plan of "delete after a week" is easy to forget. One maintenance round left several snapshots, tens of gigabytes in total, billing for a month.
- On a hypervisor, a snapshot makes the VM write into a delta file that keeps growing. Disk usage grows, backups slow down, and the VM itself gets slower. A long chain of deltas also makes consolidation slow and risky.
- An old snapshot is a false comfort. After a week the guest has changed: new data, rotated logs, changed databases. Rolling back would lose that data, so nobody will dare to use it.
- Snapshots are not off-site and not independent. They live with the server's own storage and account. They do not replace a restic copy somewhere else.

## Sweep for stragglers

Make the sweep part of every maintenance round, not an occasional cleanup.

- Cloud: list snapshots for the whole project, filter by the naming pattern, delete the ones from finished sessions.
- Hypervisor: list VMs that have snapshots and their age. Anything older than a few days needs a reason.
- Record the result: "snapshots left: none" is a useful line in the report.

## Restore from a snapshot

Only if the rollback trigger fired. Stop dependent services, restore, boot, run the same verification list as after a patch, then decide whether to retry the change later. Restoring discards everything written since the snapshot, so check what that includes before you press the button on a live service.
