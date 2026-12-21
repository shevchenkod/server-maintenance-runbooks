# Restore drill

Verify file restores monthly and rehearse a full recovery twice a year. Also after any change to what is backed up. Do the cheap level often and the expensive one regularly.

All snapshots written by `scripts/restic-backup.sh` carry the tag `complete` when the run succeeded. Restore only from those. In restic, `--tag a,b` means a AND b, while repeating `--tag a --tag b` means a OR b. Always use the comma form to be specific.

## Level 1: file level, monthly, ten minutes

```bash
export RESTIC_REPOSITORY=sftp:backup:backups/<host>
export RESTIC_PASSWORD_FILE=<RESTIC_PASSWORD_FILE>

restic snapshots --tag files,complete --latest 3
restic check --read-data-subset=5%

mkdir -p /tmp/drill
restic restore latest --tag files,complete --target /tmp/drill --include /etc/ssh --include /etc/hostname
diff -r /etc/ssh /tmp/drill/etc/ssh && echo "identical"
rm -rf /tmp/drill
```

Pass: the restore finishes, files match the live ones, `check` is clean. Note the date and snapshot id.

## Level 2: database level, quarterly, thirty minutes

Restore the dump into a scratch database, never into the live one. `--tag db,app-db,complete` selects this database only. A bare `--tag db --tag app-db` would also match other databases.

```bash
restic restore latest --tag db,app-db,complete --target /tmp/dbdrill
tail -n 3 /tmp/dbdrill/db/app-db.sql        # pg_dump ends with "PostgreSQL database dump complete"

createdb drill_scratch
psql -v ON_ERROR_STOP=1 --single-transaction -d drill_scratch -f /tmp/dbdrill/db/app-db.sql
psql -d drill_scratch -c "select count(*) from <important_table>"
```

`ON_ERROR_STOP` stops psql at the first error instead of leaving a half-restored database. Compare row counts of two or three key tables with the live database, they should be close. Drop the scratch database and delete the plaintext dump afterwards.

## Level 3: full recovery onto an empty disk, twice a year

The only test that proves the whole chain, including partitions, bootloader and network.

### 3.1 Prepare

Create a temporary VM of the same or a larger size, with its own firewall (SSH from your address only) and a drill label. Boot a rescue system and install the same restic version. Export `RESTIC_REPOSITORY` and `RESTIC_PASSWORD_FILE` with the credentials of a surviving host or a dedicated restore key.

### 3.2 Partition, format, mount

Check `lsblk` and the firmware (`[ -d /sys/firmware/efi ] && echo UEFI || echo BIOS`). Example for a GPT disk `/dev/sda` with a separate `/boot` and `/var`:

```bash
sgdisk --zap-all /dev/sda
sgdisk -n1:0:+1M    -t1:ef02 /dev/sda      # BIOS boot, harmless on UEFI
sgdisk -n2:0:+512M  -t2:ef00 /dev/sda      # EFI system partition
sgdisk -n3:0:+1G    -t3:8300 /dev/sda      # /boot
sgdisk -n4:0:+20G   -t4:8300 /dev/sda      # /var
sgdisk -n5:0:0      -t5:8300 /dev/sda      # root
mkfs.vfat -F32 /dev/sda2
mkfs.ext4 -L boot /dev/sda3
mkfs.ext4 -L var  /dev/sda4
mkfs.ext4 -L root /dev/sda5
```

Mount parents before children. Root first, then `/boot`, then `/boot/efi` inside it, then `/var`. Mounting `/boot` after the EFI partition would hide the EFI mount.

```bash
mount /dev/sda5 /mnt
mkdir -p /mnt/boot /mnt/var && mount /dev/sda3 /mnt/boot && mount /dev/sda4 /mnt/var
mkdir -p /mnt/boot/efi && mount /dev/sda2 /mnt/boot/efi
findmnt -R /mnt        # compare with the mount inventory in BACKUP_PATHS
```

### 3.3 Restore the files

Choose one snapshot first and use it for everything. Its `run-<epoch>` tag ties the files to the database dumps of the same run, so they never come from different nights.

```bash
SNAP=$(restic snapshots --tag files,complete --latest 1 --compact | grep -Eo '^[0-9a-f]{8}' | head -n 1)
RUN=$(restic snapshots "$SNAP" --compact | grep -o 'run-[0-9]*' | head -n 1)    # note both
restic restore "$SNAP" --target /mnt --exclude /boot/efi
```

`/boot/efi` is excluded because FAT cannot hold Unix ownership. The bootloader install repopulates it. One snapshot holds every path in `BACKUP_PATHS`, so each filesystem you mounted under `/mnt` gets its share. One you forgot to mount ends up as plain directories on the root disk. The excludes file removed the volatile directories, so they do not exist on the new disk. Create them before anything is bind-mounted:

```bash
mkdir -p /mnt/{dev,proc,sys,run,tmp,mnt,media,var/tmp}
chmod 1777 /mnt/tmp /mnt/var/tmp
```

### 3.4 Restore the databases

Live database directories are excluded from the file snapshot on purpose, so applications have no data yet. Restore the dumps of the same run (`$RUN` from 3.3). The rescue system keeps `/tmp` in memory and loses it on reboot, so put the dumps on the target disk in a root-only directory:

```bash
install -d -m 700 /mnt/root/restore-dumps
restic restore latest --tag "db,app-db,$RUN" --target /mnt/root/restore-dumps
```

After the first boot (3.7) the dumps are in `/root/restore-dumps`. Load each into a freshly initialised database service the way Level 2 does, with `ON_ERROR_STOP`, then delete the directory because the dumps are plaintext. SQLite copies, if you stored them as files, are restored to their original path instead.

### 3.5 Recreate identity files

The restored `/etc/fstab` refers to the old disk UUIDs and will not boot. Generate it from what is mounted, so separate `/boot` and `/var` are included:

```bash
findmnt -rn -R /mnt -o TARGET,FSTYPE,SOURCE | while read -r target fstype src; do
  t=${target#/mnt}; t=${t:-/}
  pass=2; [ "$t" = / ] && pass=1
  opts=defaults; [ "$fstype" = vfat ] && opts=umask=0077
  echo "UUID=$(blkid -s UUID -o value "$src") $t $fstype $opts 0 $pass"
done | tee /mnt/etc/fstab
```

Network: compare `ip -br link` with the restored configuration. Interface names or MAC addresses may differ. Remove `/mnt/etc/udev/rules.d/70-persistent-net.rules` if present and fix the netplan or networkd file so it matches the new interface. On a cloud image a minimal DHCP entry is enough.

### 3.6 Chroot, bootloader, neutralise the clone

```bash
for d in dev proc sys run; do mount --rbind /$d /mnt/$d; done
chroot /mnt /bin/bash
  grub-install /dev/sda          # UEFI: grub-install --target=x86_64-efi --efi-directory=/boot/efi
  update-initramfs -u -k all
  update-grub
  systemctl disable restic-backup.timer    # and application backup jobs: a clone must not write into live backups
  exit
umount -R /mnt
```

### 3.7 Boot and verify

Reboot from the disk and load the databases from `/root/restore-dumps` (3.4), then delete that directory. Check: hostname, `systemctl is-system-running`, `systemctl --failed`, the application health endpoint, database integrity and row counts. Delete the temporary VM and its firewall, list resources by the drill label and confirm none remain. Record the elapsed time, your real recovery time.

## What to record after every drill

| Item | Example |
|---|---|
| Date and level | 2026-03-14, level 3 |
| Snapshot restored | id and timestamp |
| Result | pass, or what failed |
| Time taken | 21 s restore, 35 min total |
| Follow-ups | fixes, with an owner |

## Common findings

- The password in the password manager did not match the file on the host.
- A separate filesystem was never in `BACKUP_PATHS`.
- The restored system booted with the wrong network settings or the old fstab.
- Dumps restored into the rescue system's `/tmp` were gone after the reboot.
- A dump was empty because its command failed silently. Streamed dumps must fail the run.
