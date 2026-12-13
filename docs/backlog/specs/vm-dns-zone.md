# VM-DNS-ZONE: the DNS zone is per VM, looked up by name

Implementation details for the GitHub issue with this key. Requirements: FR-S.7, FR-2.2, NFR-1. Decision: [ADR 0023](../../decisions/0023-tenants-own-roots-cross-state-moves.md), point 6 (owner, 2026-12-13).

Mockup: `docs/mockups/console/tenant-request.html` (the DNS zone select; the rest of the form is `request.html` as approved).

## Scope

- **Modules.** Both take `dns_zone` (a zone name) in place of `zone_id`.
  - **`tf-config/modules/vm`:** `data "cloudflare_zone" "this" { count = var.dns_record ? 1 : 0, name = var.dns_zone }`, the same `count` as its record (`cloudflare_record.this[0]` already). The record's `zone_id` is `data.cloudflare_zone.this[0].id`. `dns_zone` may be null only when `dns_record` is false (a validation). `tf-config/test-boot` passes `dns_zone = null`.
  - **`tf-config/modules/vm/imported`:** the data source and the record stay **without** `count`: `data.cloudflare_zone.this.id`. The record's address stays `module.<vm>.cloudflare_record.this` in this issue, so the seven imported VMs' records don't move in state here. VM-ONE-SHAPE, which follows, deletes `modules/vm/imported` and moves every record to `this[0]` with `modules/vm`'s existing `moved` block; TENANT-MOVE imports to `this[0]`.
- **Roots.** Remove `variable "cloudflare_zone_id"` from every root's `variables.tf`: `homealert`, `fleet`, `shadetree`, `platform`, `network`, `host`, and `test-boot`. Also remove `cloudflare_zone_id` from `tf-config/shared.tfvars`, and pass `dns_zone = "hostilecity.net"` in `platform/spike.tf`. These are hand-written files, changed in this issue's pull request by hand.
- **The legacy roots' tenant lookup goes, in the same hand edit.** Each of the four legacy `providers.tf` passes `tenant_port_group = var.tenants["<name>"]` to `modules/placement`, and each `variables.tf` declares `tenants`. Remove both: a legacy tenant never has a VLAN, and a new tenant with the same name (TENANT-CREATE) would otherwise put its port group into the legacy root. The owner accepted this hand edit on 2026-12-13. Each root's plan still shows no changes, since no VM there uses `tenant_network_id`. One exception: Create tenant stays on (owner, 2026-12-13), so a project may have an ADR 0021 tenant with VMs requested into its legacy root. That root keeps both lines, with a comment naming the tenant, until those VMs have moved out (TENANT-RENAME's mapping). The pull request lists which roots kept them, and why.
- **Instance files.** `Generated::InstanceFile` takes `dns_zone:` (a DNS name, validated against the integration's zones when a request is made, and by shape always), and writes `dns_zone = "<zone>"` in place of `zone_id = var.cloudflare_zone_id`. `ChangeRequest.generated_values` and `Instance#file_values` carry it, so resizes and moves keep it.
- **The conversion.**
  - A rake task (`bin/rails tenants:convert_dns_zone`) renders every current instance file again with the console's generator and its last values plus `dns_zone`. The zone name is read from Cloudflare for the zone ID in `shared.tfvars` (hostilecity.net today), so each checksum is the console's.
  - The module change, the roots' variables and the files land in one pull request.
  - Before it merges, the worker plans each of the four VM roots on its head (`Plan` on the pull request's commit, as for any change): each must show **no changes**. CI's `terraform validate` covers the shapes.
  - The owner applies nothing: a no-change plan needs no apply.
- **The Cloudflare check** (`Integrations::Checks::Cloudflare`). The owner approved giving the token Zone Read on 2026-12-13. The check also proves the token can look a zone up by name (`GET /zones?name=<zone>` returns it), and records the zones it read DNS in, with their names, on the integration (`check_results`). The settings' `zones` list stays the allowlist, and a visible zone outside it still fails the check (NFR-1).
- **Request VM** gains a **DNS zone** select:
  - the zones of the integration's last passing check;
  - with one, it's selected; with more, none is;
  - a request without one is refused with "Choose a DNS zone";
  - with no passing check, the form is refused with a link to the integration.

  It shows the resulting name: `<name>-vm.<zone>`. Resize and move never offer the zone.
- **Docs.** `README.md`'s Terraform section and `tf-config/projects/*/README.md` mention the zone per instance.

## Edge cases

- A token with DNS Edit but not Zone Read makes every plan fail on the data source. The check catches this first: "Can't look zone hostilecity.net up by name: give the token Zone Read".
- A zone removed from the token later: plans of VMs in it fail, saying which zone. The check flags it.
- `dns_name` (lb's `lb`) is kept as is: the record is `lb.hostilecity.net`.

## Test notes

- `terraform test` in `modules/vm` with a mocked Cloudflare provider: the data source is read, and skipped when `dns_record` is false.
- An `InstanceFile` spec: `dns_zone` is written and the checksum is stable. A request spec: the zone select's three states.
- The conversion task's spec: given the seven instance files on main, it writes them with `dns_zone = "hostilecity.net"` and nothing else changed. The pull request records each root's no-change plan.
