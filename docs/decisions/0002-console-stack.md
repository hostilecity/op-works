# ADR 0002: Console stack

- Status: Proposed
- Decision issue: DEC-02
- Requirements: `FR-1.1`, `FR-S.6`, `NFR-4`

## Context

The owner runs fleet-cmdb and Shadetree on Rails 8.1 with the Solid libraries, deployed by GitHub Actions on a self-hosted runner. One more app should not add a new pattern.

## Decision

- The console is a Rails 8.1 app on Ruby 3.4 in `console/`, with PostgreSQL, Solid Queue, Solid Cache and Solid Cable, Hotwire (Turbo and Stimulus), and RSpec.
- Styling uses Tailwind, as Shadetree does, because the cloud-console look (FR-S.6) needs more custom components than fleet-cmdb's plain CSS.
- Live run logs stream with Turbo Streams over Solid Cable.
- It is deployed from GitHub Actions on the self-hosted runner, published through the Cloudflare tunnel behind Access. The deploy tool is Kamal, as Shadetree's (ADR 0011).

Rejected: a separate repository (the console's whole job is to edit this repository's files, and the proposal asked for it to live here); a JavaScript single-page app (more moving parts for one operator).

## Consequences

- The console shares conventions, CI and deploy shape with the owner's other apps.
- The worker image must also contain Terraform, Packer, Ansible and restic at pinned versions (ADR 0003).
