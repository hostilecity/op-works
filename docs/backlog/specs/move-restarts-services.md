# MOVE-RESTARTS-SERVICES: a move restarts a VM's managed services once its new network is up

Implementation details for the GitHub issue with this key. Requirements: FR-6.7 (moves), FR-4.2 (services installed and kept by Ansible). Owner, 2026-12-15: a VM with the docker service installed counts as running a managed service, so the console assumes its containers need a restart whenever the VM's network changes under them.

## Why

stg-shadetree's move (2026-12-15) restarted the VM into tenant shadetree before Kea served the tenant's subnet. Docker started the containers at boot with no DHCP lease: the host's `/etc/resolv.conf` had no nameserver, so each container's resolver fell back to `127.0.0.1` and `::1` ("Used default nameservers"). The VM later got its lease and DNS from Kea, but the containers kept the empty setting: Sentry failed with "Temporary failure in name resolution" until the owner ran `docker restart` by hand. Docker copies the host's resolver settings when a container starts and never re-reads them.

## Scope

1. **A step at the end of a move.** After the move's address and DNS checks pass, the worker runs a restart of the VM's managed services over its existing SSH path (Ansible, as for services and backups):
   - **docker:** restart every running container (`docker restart` on `docker ps -q`), kamal-proxy included, one at a time so a release's two app containers never stop together. Then check name resolution inside each restarted container (`getent hosts` of a public name) and fail the step, naming the container, if one still can't resolve.
   - The step runs only for VMs whose services file lists `docker` (or a catalog entry that depends on it, such as `postgres` or `github_runner`). Others skip it with a line in the run log.
   - Each catalog role can declare that it needs a restart after a network change (for example a `network_restart` handler or a flag in the catalog), so later services join without changing the move.
2. **Docker waits for the network at boot.** The `docker` role adds a systemd drop-in so `docker.service` has `After=network-online.target` and `Wants=network-online.target`, and enables the distribution's wait-online service for the interface's DHCP client. A boot with slow DHCP then starts containers with the lease's DNS.
3. **The same restart is available by hand** for other network changes (DHCP server changes, a gateway or DNS change on a tenant): a worker run from the instance page's Services tab, recorded in the audit log like other service runs.

## Out of scope

- Restarting the VM itself: the move already restarts it once.
- Rewriting containers' DNS settings by hand or pinning DNS servers in Docker's `daemon.json`: containers follow the host's DHCP settings.

## Notes

- The step must be resumable like the move's other steps, and a failure here never reverts the move: the VM is already in its tenant and reachable.
- The check inside containers uses a name the tenant can resolve through its gateway (DNS to OPNsense is a built-in rule), not one that needs egress.
