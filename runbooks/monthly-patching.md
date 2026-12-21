# Monthly patching

A calm, repeatable cycle for Debian and Ubuntu hosts, with or without containers. One host at a time unless the hosts are identical and independent.

## 0. Decide the window

- Production with users: agree a window and a rollback point before you start. A reboot is downtime.
- Your own utility hosts: you can run the plan straight through and report afterwards.
- Check that nobody else is working on the same host. Two people on one box produce confusing logs.

## 1. Pre-flight

Run `scripts/preflight.sh` on each host and read the output.

| Check | Stop if |
|---|---|
| Free disk on `/` and `/var` | under 20 percent, or under twice the size of any backup you are about to take |
| Pending reboot flag | already set; decide about it before adding more changes |
| Failed units | any; note the baseline so you can tell old failures from new ones |
| Pending updates | many held-back or phased packages; look at why |
| Memory and load | the host is already struggling |

Also record a baseline you will compare with later: running services, container list, listening ports, and the HTTP status of each public URL.

```bash
systemctl list-units --type=service --state=running --no-legend | awk '{print $1}' | LC_ALL=C sort > /root/before-services.txt
docker ps --format '{{.Names}} {{.Status}}' 2>/dev/null | LC_ALL=C sort > /root/before-containers.txt
ss -tlnH | awk '{print $4}' | LC_ALL=C sort > /root/before-ports.txt
```

Sort both lists with the same locale on the same host. Different sort orders make `comm` useless.

## 2. Safety net

1. Confirm the last restic run is recent and good: `scripts/restic-check.sh`.
2. Take a service-native backup only of what the change touches, after checking free space.
3. For a risky change take a snapshot, see `snapshots.md`. It is a rollback for this session only.
4. Copy any config you will edit: `cp -p file file.bak-$(date +%F)`. Remove the copy once verified.

## 3. Apply

```bash
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade
```

- Containers: updating the container engine restarts every container. Expect a short outage.
- Set log rotation for containers and a size cap for the journal before restarting the engine, so new settings apply to recreated containers.
- After recreating a database container, restart its clients. They often keep a dead connection and recover only one worker at a time.
- Application updates (database minors, dashboards, mail stacks) go after the OS, one at a time, each with its own backup and rollback tag.

## 4. Reboot

Reboot when the kernel, libc or init changed, or when the reboot flag is set. Follow `reboot-and-network-changes.md` for order and waiting. Do not reboot a client machine without an agreed time.

## 5. Verify with evidence

- `uname -r` shows the new kernel.
- `systemctl --failed` is empty or matches the baseline.
- Services and containers match the baseline lists. Some units are on-demand and not a regression.
- Real URLs return the expected status codes, for example `curl -s -o /dev/null -w '%{http_code}\n' https://example.com/health`.
- Ports are as before, from outside as well. Scan from a host that is not in the allow list, or the result is flattering.
- Mail hosts: send one message in and one out, then read the queue and the log.
- A failing mount unit after a reboot is not necessarily your doing. Check `fstab` and whether the mount ever worked.

## 6. Rollback

| Situation | Action |
|---|---|
| Config edit broke a service | restore the `.bak` file, reload, verify |
| Package problem | `apt-get install <pkg>=<old version>`, hold it, note why |
| Container image problem | start the previous image tag you saved before the update |
| Host does not boot or is badly broken | restore the session snapshot, or rebuild from restic |

Decide the rollback trigger before you start, for example "service not healthy 15 minutes after reboot".

## 7. Clean up and record

- Remove old kernels after booting the new one, then `apt-get autoremove --purge && apt-get clean`.
- Prune dangling container images. Do not prune all images where rollback tags are kept on purpose.
- Delete the session snapshot as soon as the checks pass, then list every snapshot in the project and report what remains.
- Write down what changed, versions before and after, disk before and after, and what is left for next time.
