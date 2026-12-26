# OPS-ACTIONS-LOCKDOWN: lock down Actions for the public repository

Implementation details for the GitHub issue with this key. Goal, requirement IDs, acceptance criteria and blockers live in [`../issues.yml`](../issues.yml). Requirements: [`requirements.md`](../../requirements.md) (NFR-1). Background: [`docs/runbooks/runner-vms.md`](../../runbooks/runner-vms.md), review R148-1.

**Reworded on 2026-12-23 (proposed, for the owner):** the first version asked for a runner group limited to `deploy.yml` on main, and offered a push ruleset. GitHub's Free plan has neither for this repository (below).

## Context

The repository went public on 2026-12-06 and CI moved to GitHub's hosted runners (#148). A pull request runs its own copy of the workflow files, so one could ask for the self-hosted `op-works-deploy` runner, which reaches the console's instance over SSH. `spec/config/workflows_spec.rb` only checks the committed workflows. GitHub's settings are the boundary. These are owner steps there; nothing in the repository changes.

## What GitHub's Free plan offers here

From GitHub's docs, 2026-12-23. The organization's own settings pages have the last word.

| | Free, public repository |
|---|---|
| Rulesets on branches | Yes |
| Approval before an outside contributor's workflows run | Yes |
| An environment that takes deployments from main only, with its secrets | Yes |
| Runner groups | For runners of the whole organization, by the changelog of 2024-10-17. The docs name Free in one place and Team in another |
| A runner group limited to selected workflows | No: only GitHub Enterprise's docs have it |
| A push ruleset on `.github/workflows/**` | No: private and internal repositories on paid plans |

## Steps (owner)

1. **Fork pull requests: done** (owner, 2026-12-23). The policy is `all_external_contributors`.
2. **Ruleset on `main`: done** (owner, 2026-12-23). It has the rules `deletion`, `non_fast_forward`, `pull_request` and `required_status_checks`.
3. **The runner:** registered to this one repository, not to the organization. Other repositories then can't use it, and there is no group to set.
4. **Who can push:** Settings, Collaborators and teams, and the installed GitHub Apps. Only the owner and the console's app have write access.
5. **The `console` environment:** Settings, Environments, `console`: deployment branches, `main` only.

## What stays open

Anyone who can push a branch here can run a workflow on the runner, and reach what it reaches. The environment keeps the deploy secrets from it, not the network. So write access is the boundary, and an outside pull request is approved only after its workflow changes are read.

If the organization's **New runner group** shows **Workflow access**, or it moves to a plan that has it, use it: a group with op-works only, public repositories allowed, and `hostilecity/op-works/.github/workflows/deploy.yml@refs/heads/main`, with the runner registered to the organization.

## Check

```sh
gh api repos/hostilecity/op-works/rules/branches/main --jq '.[].type'
gh api repos/hostilecity/op-works/actions/permissions/fork-pr-contributor-approval
gh api repos/hostilecity/op-works/environments/console/deployment-branch-policies --jq '.branch_policies[].name'
gh api 'repos/hostilecity/op-works/collaborators?permission=push' --jq '.[].login'
```

They print the four rules above, `all_external_contributors`, `main`, and the owner alone. Then a direct push to main is refused, and Deploy still runs.
