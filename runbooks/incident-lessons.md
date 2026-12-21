# Incident lessons

Each lesson has a rule, a short account of what happened, and the reason the rule holds. The accounts are anonymised.

## 1. Check free disk before a large backup

Rule: before any backup, dump or image prefetch, compare free space with the estimated size and continue only with twice the margin.

What happened: a full application backup was written to the same disk that held the mail store of a production server. Free space was a fraction of the data size.

Why: the disk hit 100 percent, the mail server started rejecting incoming mail with "insufficient system storage", and container health checks failed. Back up only what the change touches, or write elsewhere.

## 2. Test a network or boot change with a reboot before you leave

Rule: change, reboot while the old setup still works, confirm SSH, and only then take the next step.

What happened: an interface file was rewritten to match NICs by a name pattern and checked with a dry run. The NIC model was then swapped on a VM hosted on another site. The pattern did not match at boot and the machine came up without a network, even after reverting the swap.

Why: a dry run does not read the file at boot time. Someone had to type the fix at a remote console.

## 3. Delete snapshots right after the checks pass

Rule: a pre-change snapshot is deleted in the same session, then the project is swept for stragglers.

What happened: after a maintenance round the plan was to delete the snapshots in about a week. Nobody did, and several of them billed for a month.

Why: an old snapshot is also useless as a rollback, because rolling back would discard a week of data.

## 4. Enable the timer, then prove it fires

Rule: after installing a systemd service and timer, run `systemctl enable --now`, then check `is-enabled` and `list-timers`, and look for a new backup the next morning.

What happened: backup units were deployed to a group of servers the same day. None was enabled, and it was noticed only while preparing a restore test.

Why: unit files in place do nothing. The setup looked perfect and had no schedule.

## 5. Monitor the last-success timestamp, not the absence of errors

Rule: alert on the age of the last complete run. A job that never starts produces no error.

What happened: a mail server kept sending certificate-expiry alerts to an administrative mailbox that nobody read, while the certificate was already expired on every mail port.

Why: silence and success look the same in an inbox. A timestamp that something else watches closes the gap, and an alert needs a reader.

## 6. A restored clone must not run the original's jobs

Rule: disable the backup timer and application backup jobs on a restored copy before its first boot.

What happened: while preparing a full-server restore test it became clear that the clone has the same host name, the same repository password and the same schedule as the original.

Why: left alone, the clone would write into the live repository and the live backup folders and pollute them.

## 7. Cron files with loose permissions are ignored

Rule: files in `/etc/cron.d` must be owned by root and not group or other writable, mode 644 or 600. Check the log after installing one.

What happened: a nightly backup job did not run for over a week. The file had been created with mode 664.

Why: cron logs an "insecure mode" line in the journal and skips the file. Nothing else complains.

## 8. Do not trust a shell check that pipes into `grep -q` under pipefail

Rule: write the output to a file first, then grep the file. For waiting on a process use `pgrep -f "[u]pdate.sh"`, not `pgrep -f update.sh`.

What happened: a verification step reported "FAIL, no database in dump" for a good archive. Separately, a wait loop for an update script never ended.

Why: `grep -q` exits at the first match and the producer gets SIGPIPE, so the pipeline fails on a good result. A `pgrep` pattern matches the shell that is running the wait loop itself.

## 9. Test exposure from a vantage point that is not on the allow list

Rule: scan external ports from a host that is not allow-listed in your firewall, and read the firewall rules directly as well.

What happened: a port scan from the office network reported admin ports as open on a server and raised an alarm.

Why: the office address was allow-listed in the firewall, so the scan saw ports that the public cannot reach.

## 10. Audit firewall allow-lists for addresses you no longer own

Rule: for every `/32` in an allow-list, confirm it is still yours: a server in your account, a documented admin address, or a client's. Remove the address when you delete a server.

What happened: an old server was deleted without cleaning up the rules. Its public address was recycled by the provider and now belonged to a stranger's site, which still had unrestricted access to SSH and admin ports.

Why: cloud providers hand addresses out again, and an allow-list entry has no expiry.

## 11. A mail relay must authenticate

Rule: hosts that send through your mail server log in on the submission port. Do not add their addresses to the trusted networks and do not tunnel into the server so that connections arrive as local.

What happened: a hand-edited trusted network plus an SSH tunnel from a web host let anyone on that host relay mail without a password. The server's address ended up on two blocklists.

Why: a connection that arrives from a trusted address is not asked who it is.

## 12. Never print secrets while checking something else

Rule: read tokens inside a script that prints nothing. Mask before you truncate: `sed -E 's/[A-Za-z0-9_-]{16,}/<x>/g'` first, `cut` afterwards.

What happened: a pipeline cut each line to 80 characters and only then masked strings of 40 or more characters. The cut ran first and left a token fragment shorter than the mask length, so half of an API token was printed.

Why: truncation before masking defeats the mask. Treat any printed fragment of a credential as leaked and rotate it.
