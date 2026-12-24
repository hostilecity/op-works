# ACCESS-EGRESS: allow an instance egress to an existing OPNsense alias

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (FR-6.5, AC-6.4). Decision: [ADR 0016](../../decisions/0016-access-policies-in-opnsense.md). Mockup: [`access.html`](../../mockups/console/access.html), the Reaches table and "Allow egress to an alias".

## Scope

- **Aliases are OPNsense's.** The owner makes and changes them in OPNsense (Firewall › Aliases), for example a URL table of `https://api.fastly.com/public-ip-list`. The console never creates, edits or deletes one, and the Terraform network project only refers to them by name.
- **Sync.** A worker job reads `GET /api/firewall/alias/search_item` with the OPNsense integration, on a schedule and when the owner chooses Sync now. It stores each alias's name, type and description, leaving out the console's own `opw_` aliases and OPNsense's built-in ones. The web app reads only the stored copy. The integration's existing privileges (Firewall: Alias: Edit) cover the read.
- **Grant.** An egress grant is an instance, an alias name, ports and a protocol, and a reason. It renders in the instance's `access_<name>.tf` as a pass rule on the instance's network interface, from the instance's host alias to the named alias, through the same change request, plan, second-factor approval and apply from main as other grants. Revoking is a change request too.
- **Missing alias.** If a sync no longer finds an alias that a grant uses, the grant is flagged on the Access tab. The rule stays until it's revoked; the network project's plan fails while the alias is missing, and the flag says so.

- **Several at once (owner, 2026-12-23).** "how about the ability to select multiple aliases at once? (but creates rules same way as today) and the alias list should be a autosuggest based multiselect field". And of the note: "lets make the note for these always derive from alias description, so that we can select many at once."
  - Add outbound rule has one field for aliases: the chosen ones as chips, and a list searched by name and description as he types. By keyboard: the arrows, Enter, and Backspace in the empty field for the last chip. Without script, the list has checkboxes.
  - One port and protocol for all of them. Each alias gets its own rule with its own id, as if added one by one, in one change. If one is refused, none is added, the message names it, and what he chose stays.
  - There is no note to fill in: the server takes each alias's description from the last sync, without line breaks or characters that can't be seen, cut to a note's length. An alias with none gives no note. Edit note changes it afterwards. A rule to an instance's exposed port keeps its Note field.

## Acceptance criteria

- [ ] The alias list matches OPNsense after a sync, without `opw_` or built-in aliases, and the web app makes no call to OPNsense.
- [ ] Allowing a VM on private egress to an alias lets it reach the alias's addresses on the granted ports only (AC-6.4).
- [ ] Deleting the alias in OPNsense flags the grant on the next sync.
