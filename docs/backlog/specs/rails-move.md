# RAILS-MOVE: an instance moves between its tenant's rails

Implementation details for the GitHub issue with this key. Decision: [ADR 0026](../../decisions/0026-tenant-rails.md). The screens, the owner's answers and what must be tried on the homelab are in [TENANT-RAILS](tenant-rails.md). Approved by the owner on 2026-12-28; built (branch `rails-move`).

## What it adds

- **Rail** on an instance's Settings, only when the tenant has several.
- The move, its holds, its steps and Try again, as ADR 0026 section 9 has them.
- **What the instance's services must reach** from the new rail, listed and allowed in the same change (SERVICE-REACH).

- **The order:** close what no longer holds, the card, the restart, DNS, then open what is new. A stale address never gets a new opening.
- **A port open to the internet stops the move** until it is removed.
- **For 10 minutes nothing new goes on the rail it left.**
- **The approval says** that connections may fail for some minutes.

## Built, and what differs

Choices made while building, not the owner's:

- **One change of two roots,** the network project and the tenant's. Its plan is approved once, and each step's plan is made again just before it and may do only its part of what the approval lists.
- **Main has all of the move from the merge.** The rules as they are in between, with nothing new, are only in the worker's copy while it closes.
- **What lets others in to the instance opens 10 minutes after its record changed.** With nothing to let in, nothing waits. The record counts as changed only once it has the address the instance got. That address may not be another instance's, and a move resumed at its last step reads it again: another one goes to the record first, and the 10 minutes start again.
- **The move needs a record that lives 5 minutes at most** (DNS-TTL, applied), since OPNsense looks every 5 minutes. With a longer one it is refused, and says so.
- **Once merged there is no way back but forward:** Resume goes on from the step that stopped, and to put the instance back it is moved again.
- **It is offered without typing the name,** as in the mockup.
- **The rail it left** says in the tenant's Settings when it takes instances again.

Not tried on a real homelab: the last point below.

## Done when

- The plan may change only the instance's network card, then only its record's address. Anything else is refused.
- Nothing new is open before the instance has its new address and OPNsense knows it.
- A failure after each step is tried again from that step.
- An instance with a volume and PostgreSQL moves each way and keeps its data, name and backups.
