# TUNNEL-REBUILD: a rebuilt instance gets its tunnel's credential back

Implementation details for the GitHub issue with this key. Requirements: FR-4.2, FR-6.8, FR-7.2. Found on 2026-12-22 while designing INSTANCE-MAINTENANCE. Paths are of main at `9ae623e`, under `console/app/` unless they say otherwise.

## The fault

Rebuilding an instance that has Cloudflare Tunnel leaves its tunnel down. Every hostname on that tunnel, other instances' too, stops working until someone finds the way out below.

1. **The rebuild isn't refused.** `RebuildRequest#blocked` (`models/rebuild_request.rb`) never looks at the tunnel. Move does (`models/move_request.rb:265`).
2. **The credential goes with the system disk.** The role writes it to `/etc/cloudflared/credentials.json`.
3. **The install after the rebuild doesn't pass it.** `Runs::ServiceInstallJob` gives the play the service secrets and the fleet agent's values only (`jobs/runs/service_install_job.rb:53-57`). `OP_WORKS_TUNNEL_CREDENTIAL` is set in one place, `jobs/runs/service_apply_job.rb:81`, and only for a change that writes the tunnel's file.
4. **So the role stops** at "Refuse without the tunnel's credential" (`ansible/roles/cloudflare_tunnel/tasks/main.yml`), and the install fails there.

**Retry doesn't help:** it is the same run. Neither does Check and approve, nor editing a route's target: neither writes the tunnel's file. Adding or removing a route does, so its apply passes the credential.

**How it was checked.** Two throwaway specs on main, both failing: a rebuild of an instance whose services list `cloudflare_tunnel` has no refusal, and the play of a rebuild's `service_install` gets no `OP_WORKS_TUNNEL_CREDENTIAL`. The rest is read from the code; no playbook was run.

**Nothing is affected today:** no services file on main lists `cloudflare_tunnel`. When this was written, the role couldn't be installed either: it refuses without `files/cloudflare-main.gpg`, which wasn't in the repository yet.

## The fix

- **`service_install` passes the credential** when the instance has Cloudflare Tunnel, masked before anything else is logged, and only in the play's environment.
- **`service_apply` passes it whenever main's file lists the tunnel,** not only when the change writes the tunnel's file. Check and approve then repairs an instance that lost it.
- **If it can't be read,** the run fails before any play and says so. Nothing is installed.

**`TunnelWork#tunnel_credential` can't be used as it is.** Two things stand in the way:

- **It relies on an earlier `terraform init`.** It runs `terraform output` in a root that a tunnel change's plan has initialised. `service_install` and Check and approve never plan, so in their fresh clone it would fail every time. The read runs `terraform init` first, with the state bucket's key alone (`state_env`), as `state_list` and `pulled_state` do (`jobs/runs/terraform_work.rb:326` and `:339`). A tunnel change's own apply uses the same read; the second `init` there changes nothing.
- **`TunnelWork#secrets_for` opens too much, and only for a tunnel change.** It opens vSphere, Cloudflare and the state bucket. This read needs the state bucket's key alone, and `secrets_for` runs before the clone, when main's file can't be read yet.

So the decision is made twice:

1. **Before the clone,** from what the console recorded of main (`InstanceService`): with the tunnel in it, the state bucket's key is opened and masked as well. A state bucket that isn't set up fails the run there.
2. **After the clone,** against main's file. Main has no tunnel: the key isn't used. Main has it but the record didn't: the run fails before any play, saying to press Refresh and then Retry. It never goes on without the credential.

- No Terraform apply: the tunnel, its secret and its DNS records are the same before and after a rebuild.
- What an approval covers doesn't change: `ServicesPlan` is the services file and the `ansible/` tree.

Refusing the rebuild instead, as Move does, was considered. It would mean removing every route and the tunnel to take a new image, so it is only a stopgap if this can't be built before the first tunnel is installed.

## With the build

ADR 0003's tunnel amendment says that the worker reads the credential "for each Ansible run that needs it", which already covers this. The as-built note in [CLOUDFLARE-TUNNEL-SERVICE](cloudflare-tunnel-service.md) ("The credential reaches Ansible only in the apply of a change that writes the tunnel file") changes, and so does `Runs::TunnelWork`'s comment.

## Out of scope

Keeping the hostnames up during a rebuild, any change to a screen, adding Cloudflare's signing key.

## Acceptance criteria

- [ ] A spec shows a rebuild's `service_install` giving the play the credential in its environment alone, masked in the log, and an instance without the tunnel opening no state bucket key. No vSphere or Cloudflare credential reaches Terraform for it.
- [ ] A spec shows Check and approve, and an edited route, giving it too.
- [ ] These specs start from a root that was never initialised: the stand-in for `terraform output` fails unless `terraform init` ran in that folder first.
- [ ] Specs cover the record and main's file disagreeing, both ways.
- [ ] A credential that can't be read fails the run before any play.
- [ ] By hand, once a console tunnel exists: after a rebuild of its instance, its hostnames answer again with no other step.
