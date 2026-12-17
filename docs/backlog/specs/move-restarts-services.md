# MOVE-RESTARTS-SERVICES: restart a VM's managed services after a move

Implementation details for the GitHub issue with this key. Requirements: FR-6.7 (moves), FR-4.2 (services installed and kept by Ansible). Owner, 2026-12-15: a VM with the docker service installed counts as running a managed service, so the console assumes its containers need a restart whenever the VM's network changes under them.

## Why

stg-shadetree's move (2026-12-15) restarted the VM into tenant shadetree before Kea served the tenant's subnet, so the VM booted with no DHCP lease and an `/etc/resolv.conf` with no nameserver. Docker started the containers then. Inside the app container, `/etc/resolv.conf` read `nameserver 127.0.0.11` with "Used default nameservers" and `# ExtServers: [host(127.0.0.1) host(::1)]`: its embedded resolver forwarded to nothing that answered. The VM later got its lease and DNS from Kea, but Docker fixes a container's upstream resolvers when it starts, so Sentry failed with "Temporary failure in name resolution" until the owner ran `docker restart` by hand.

The root cause was the move restarting the VM before the tenant's DHCP served it; DHCP-KEA now serves every tenant. This issue makes the VM's services recover whatever the cause.

## Scope

1. **A follow-up run after the move, not a move step.** When a move reaches `done` (MoveWork's step 5), its holds lift as today, and the worker starts a `services_restart` run for the VM if its services file lists `docker`, the same way the tidy change is proposed from `moved_on`, in its own rescue so a failure to propose the tidy change never skips it. The move is not changed: no new `MOVE_STEPS` value, no hold kept, ADR 0023 point 5 untouched. A failed run has its own Retry on the run page and never reverts or reopens the move.
2. **The Docker daemon first (owner, 2026-12-17).** The run restarts the Docker daemon itself, not only the containers: it stops the long-lived containers (item 3) in reverse order, restarts `docker.service` (`systemctl restart docker`), and checks that dockerd is active (`systemctl is-active docker` reports `active` and `docker info` answers) before it starts any container. If dockerd isn't active within a timeout, the run fails with the service's state and its last journal lines, and starts no container; Retry runs it again. A container with restart policy `always` comes back when the daemon starts, before the run starts the others in order: the run lists it, restarts it again in its place in the order, and checks it like the rest.
3. **What the run restarts.**
   - Only long-lived containers: those with a restart policy of `always` or `unless-stopped`, or Kamal's labels. Kamal app containers carry `service` and `role`; accessories carry `service=<svc>-<accessory>` and no `role`. One-off containers (a `docker run --rm`, a backup's exec) are left alone. A running runner job is detected by the runner's job containers (the `github_runner` role's job label) or its `Runner.Worker` process; the run waits for it, up to a timeout, then fails with a Retry.
   - In order: dependencies first (postgres and other accessories), then app containers, then kamal-proxy last.
   - Each container stops briefly while it restarts, and so does every connection through kamal-proxy: that short outage is accepted and logged with each container's name and the time it was down. A zero-downtime restart is the app's own deploy workflow, which the console can't run (it holds neither the deploy config nor its secrets).
4. **The check, from the host.** For each restarted container, the run reads its resolv.conf (its `ResolvConfPath` in `docker inspect`), including the `# ExtServers:` line on user-defined networks, and checks that its upstream resolvers are the host's nameservers, not loopback or empty. `docker exec … getent hosts` is only used where the image has `getent`; images built FROM scratch or distroless are checked from resolv.conf alone. The name checked is one OPNsense's Unbound answers through the tenant's built-in DNS rule, so the check needs no egress.
5. **How the worker reaches the VM.** The inventory's host is the VM's DNS name, whose record has a TTL of an hour, so right after a move the worker's resolver can still return the old address. The move doesn't keep the address it read (`MoveWork#guest` holds it only in a local variable), so the run reads it itself when it starts: `VsphereGuestinfo#ipv4`, checked against the VM's tenant pool as `moved_address` does, refusing a 169.254 or out-of-pool address. It passes that as `ansible_host` in the worker's own connection variables (the inventory's refusal of `ansible_` variables from services files still holds), with `HostKeyAlias` set to the DNS name so the VM's pinned host key still applies. The button in item 6 does the same.
6. **By hand.** The Services tab of a VM with docker offers **Restart services**, the same run, for other network changes (a tenant's DNS or gateway changed, a DHCP server change). It is audited as `run.started` and `run.finished` like other service runs.
7. **Boot order.** docker-ce's own `docker.service` already has `After=` and `Wants=network-online.target`. The image keeps the installer's ifupdown DHCP setup (`99-homelab.cfg` disables cloud-init's network config), so `network-online.target` is reached through `ifupdown-wait-online.service`. The Debian installer writes `allow-hotplug <nic>`, which `ifupdown-wait-online` doesn't wait for, and nothing in `images/` changes it. So the `docker` role sets `auto <nic>` in `/etc/network/interfaces` itself, idempotently (its `--check` drift run shows the change), and enables `ifupdown-wait-online.service`; the image's `scripts/base.sh` makes the same change so new VMs boot with it. That covers slow DHCP at boot; when DHCP never answers, Docker still starts after the timeout, and item 1 or 6 restores DNS.

## Readings taken when built (2026-12-17)

Where the items above left a choice, the build took the simplest reading; each is for the owner's review:

- **A runner job** is detected by its `Runner.Worker` process alone: the `github_runner` role sets no label on job containers, and a job's containers aren't long-lived, so none is restarted.
- **Retry after a stop part way.** The run keeps the containers it stopped in `/var/lib/op-works/services-restart.json` on the VM until it has started them, so a Retry after dockerd failed to come back starts them too (a stopped `unless-stopped` container doesn't come back with the daemon).
- **A legacy tenant's VM** (Restart services by hand) has no pool to check an address against: it's reached by its DNS name, as other runs reach it. A move never targets a legacy tenant, so the run after a move always reads the guest's address.
- **The name `getent` looks up** is the VM's own DNS name, the inventory's.
- **Restart services** asks to confirm (the expected outage), opens the run's page, and isn't offered on the console's own VM, whose Docker runs the worker (CONSOLE-MOVE-RUNBOOK restarts it by hand).

## Out of scope

- Restarting the VM: the move already restarts it once. Restarting the Docker daemon is in scope (item 2).
- Pinning DNS servers in Docker's `daemon.json` or editing containers' resolv.conf: containers follow the host's DHCP settings.
- A per-role "restart after a network change" flag in the catalog: docker is the only service that needs it today. Add one to FR-4.1 when a second service does.
