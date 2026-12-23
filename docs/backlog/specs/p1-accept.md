# P1-ACCEPT: Phase 1 acceptance and delivery note

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (AC-1.1, AC-1.2, AC-1.3, AC-1.4, NFR-5).

## Context

Gate for Phase 2.

## Scope

- Run each criterion; record what was built, tested and left out.

## Acceptance criteria

- [ ] AC-1.1 to AC-1.4 each have recorded evidence in the delivery note.
- [ ] Page load times at the current fleet size are recorded against NFR-5.

## Notes

- **The delivery note** is [`docs/delivery/phase-1.md`](../../delivery/phase-1.md). It records the automated evidence for each criterion and the local NFR-5 timings. A checklist covers the steps only the deployed console can prove, each with a blank Result.
- **AC-1.4 is met in part.** Live fleet-cmdb state needs fleet-cmdb's operator API (FLEET-API), and the note asks the owner to decide.

## Where it stands (2026-12-23)

From main and its merged pull requests. What only the console's pages can show isn't claimed here.

**Done**
- Built, deployed and in daily use: the first four of the note's owner actions can be seen to work (the `console` environment, the first deploy, plain values and lock files on main, the pinned host certificate a plan needs).
- AC-1.3 is defined as a spec, and it passes.
- The six imported instances: the console has since planned, changed or moved each but lb, all from the import (#251 to #428).

**Left**

| What | Who | How long |
|---|---|---|
| AC-1.1: Instances lists every instance with its real size, address and DNS name, and each tenant's newest plan says "No changes." The note's list of six is out of date: sandbox is retired, and four are in tenants of their own | Owner | 5 minutes |
| AC-1.2: change a throwaway instance's memory in ESXi, press Refresh, see it as drifted, put it back. Not sandbox, which the note names: it's gone | Owner | 15 minutes |
| AC-1.4: sign in with an address that isn't allowed, and see it refused | Owner | 2 minutes |
| AC-1.4: decide whether it is met. The note says fleet-cmdb has no API to read. It has one now (ADR 0015), and the console shows the state of each host it registered. lb and the console's own instance have no agent | Owner | A decision |
| NFR-5: how long each page takes on the real console | Owner | 10 minutes |
| Fill in the note from those answers, bring its list and its decision up to date | Agent | After the owner's part |
