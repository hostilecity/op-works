# OPS-ACTIONS-LOCKDOWN: lock down Actions for the public repository

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (NFR-1). Background: [`docs/runbooks/runner-vms.md`](../../runbooks/runner-vms.md), review R148-1.

## Context

The repository went public on 2026-12-06 and CI moved to GitHub's hosted runners (#148). A pull request runs its own copy of the workflow files, so a pull request could ask for the self-hosted `op-works-deploy` runner on lb, which reaches the console VM over SSH. `spec/config/workflows_spec.rb` only checks the committed workflows. GitHub's settings are the boundary. These are owner steps in GitHub's settings; nothing in the repository changes.

## Steps (owner)

1. **Fork pull requests.** Repository Settings → Actions → General → "Fork pull request workflows from outside collaborators": "Require approval for all external contributors".
2. **Runner group.** Organization Settings → Actions → Runner groups → New runner group (for example `homelab-deploy`):
   - Repository access: selected repositories, `op-works` only.
   - "Allow public repositories": on. Without it, Deploy never gets a runner.
   - Workflow access: selected workflows, `hostilecity/op-works/.github/workflows/deploy.yml@refs/heads/main`.
   - Move lb's runner into the group. Later, the `runner` VM (#50) joins the same group.
3. **Ruleset.** Repository Settings → Rules → Rulesets → New branch ruleset, targeting `main`:
   - Require a pull request before merging.
   - Required status checks: `Console CI` and `Infra CI`.
   - Block force pushes, and restrict deletions.
   - If the plan offers it, add a push ruleset restricting file paths `.github/workflows/**` to pull requests.
   - Bypass: none, or the owner only. The console's GitHub token merges through the API after checks pass, so it doesn't need a bypass.

## Check

- On a branch, push a workflow with `runs-on: [self-hosted, op-works-deploy]` and `on: push`. Its job stays queued with "Waiting for a runner" and never starts. Then delete the branch.
- Deploy (Run workflow on main) still runs on lb's runner.
- A direct push to main is refused.
