# Reboots and network changes

Reboots are routine. Network and boot configuration changes are the ones that strand a machine, usually one you cannot reach physically.

## When a reboot is needed

- `/var/run/reboot-required` exists, or `needrestart` reports a kernel or libc update that cannot be restarted in place.
- A new kernel was installed and you want to prove it boots.
- A library update left services running old code. `needrestart -r a` restarts services, but libc changes still call for a reboot in a quiet window.

## Order of reboots across hosts

1. Hosts that nothing depends on first: test boxes, your own utility servers.
2. Hosts that hold state next, one at a time: databases, storage, mail.
3. Hosts that others depend on (DNS, VPN, authentication, gateways) last, or one by one with a check in between. If your own DNS or VPN host goes down, you may lose the way to reach the rest.
4. Never reboot two hosts that back each other up at the same time.
5. Tell people who use the host before you reboot it. Tell other administrators too, so nobody mistakes the outage for tampering.

## Before the reboot

- Save the baseline: running services, containers, listening ports.
- Check that every service you need is enabled at boot. A service started by hand last month will not come back.
- Check `/etc/fstab` for mounts that are unreachable or use outdated options. A failing mount can stall boot.
- Have console access ready: provider console, hypervisor console or a rescue mode.

## During and after

```bash
systemctl reboot
# from your workstation, wait until SSH answers, then:
ssh root@203.0.113.10 'uname -r; systemctl is-system-running; systemctl --failed --no-legend'
```

Wait for a real answer from the service, not for `systemctl is-active`. Some services are active for several seconds before they accept connections, for example a DNS filter that loads its lists first. Containers with health checks may need a minute to settle. Count containers and compare with the baseline.

Then run the verification list from `monthly-patching.md`.

## Network and boot changes: prove them with a reboot

Applies to interfaces, netplan or networkd files, grub, fstab, firewall defaults and anything read at boot.

1. Make the change while the old, working setup is still available as a fallback.
2. Check syntax with the tool (`netplan generate`, `ifquery`, `sshd -t`). This is necessary and not sufficient.
3. Reboot the machine, with someone or something able to reach the console.
4. Confirm that SSH is back and the interfaces carry the expected addresses.
5. Only then take the next risky step, such as powering off to swap a virtual NIC or moving the VM.

For remote changes that can cut your own connection, use a timed rollback. `netplan try` reverts after a timeout if you do not confirm. For firewalls, schedule `at now + 5 minutes` with a command that restores the previous rules, and cancel it when you are sure.

Keep a one-line rollback ready and written down before you start, for example "restore `/etc/netplan/01-main.yaml.bak` and run `netplan apply`".

If a change cannot be tested safely, say so and do not do it on a machine that is hard to reach.

## Changing hardware settings of a VM

Changing the virtual NIC model or the disk controller changes the interface names inside the guest. A network config that matches on a fixed name or on a driver pattern may not match after the swap. Match interfaces by MAC address or by a pattern you have already tested on this exact model, and keep the old adapter configuration until the new one has booted cleanly.
