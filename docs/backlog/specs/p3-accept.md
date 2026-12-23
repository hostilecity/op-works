# P3-ACCEPT: Phase 3 acceptance and delivery note

Implementation details for the GitHub issue with this key. The issue states only the goal and acceptance criteria; this file is the source of truth for everything else. Goal, requirement IDs, acceptance criteria, and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (AC-3.1, AC-3.2, AC-3.3).

## Context

Gate for Phase 4.

## Scope

- Run each criterion; include one deliberately failing build.

## Acceptance criteria

- [ ] AC-3.1 to AC-3.3 each have recorded evidence in the delivery note.
- [x] The README's manual image steps are replaced by a pointer to `images/`.

## Where it stands (2026-12-23)

From main and its merged pull requests. What only the console's pages can show isn't claimed here.

**Done**
- Built. The README points to `images/`, and the #103 re-import is applied.
- AC-3.3 in part: an image is promoted and used. #445 requested testbox from build `debian13-2026-w50-6`, and `console.yml` names no default image, so the console can only have taken it from a promotion.

**Left**

| What | Who | How long |
|---|---|---|
| AC-3.1: on Images, find two weekly builds in a row that `system` started (Sundays 13 and 20 December would do), each with every gate Passed and its facts. If one is missing or failed, two more Sundays are needed | Owner | 5 minutes, or two weeks |
| AC-3.2: **Build now**, then power the test VM off in ESXi while it boots. The build fails and names the gate, an email comes, and the default stays | Owner | About an hour, mostly waiting |
| AC-3.3: testbox's page names its image, and Images counts it under Used by | Owner | 2 minutes |
| Fill in the note, which still says "project fleet" for its trial instance | Agent | After the owner's part |
