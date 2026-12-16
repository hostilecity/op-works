# FIREWALL-CLEANUP: remove the hand-made OPNsense rules and aliases the cleanup list marks

Implementation details for the GitHub issue with this key. Requirements: FR-6.7. The plan is in [firewall-cleanup-spike.md](firewall-cleanup-spike.md), scope 3: FIREWALL-CLEANUP-SPIKE makes the inventory and the cleanup list, and the owner approves both the list and the window plan before this issue starts.

## Scope

- Only hand-made rules and aliases the approved list marks replace or remove. Console-managed (`opw_`) objects are Terraform's and never touched here.
- A config backup first; restoring it is the rollback.
- Removals in the list's order, in groups; after each group, the spike spec's named checks, with each result recorded on the issue. A failed check stops the window: restore or put back the group's rules before going on.
- Done by the owner in OPNsense: the console never changes hand-made rules (ADR 0016).
