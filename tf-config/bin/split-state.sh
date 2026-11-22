#!/bin/sh
# Split the single tf-config state into one state per project (P0-STATE-SPLIT, #53; ADR 0010).
#
# Moves each VM and its DNS record from the old root's state (prefix terraform/state) into
# its project's state (prefix projects/<project>), renaming addresses to the vm module's.
# Nothing is created or destroyed in vSphere or Cloudflare: only state changes.
#
#   cd tf-config && bin/split-state.sh            # dry run: shows every move, pushes nothing
#   cd tf-config && bin/split-state.sh --apply    # does it
#
# Safe to stop at any point before the pushes. Backups of every state are written outside
# the repository first ($BACKUP_DIR, default ~/op-works-state-backups/<timestamp>/).
set -eu

apply=false
[ "${1:-}" = "--apply" ] && apply=true

here="$(cd "$(dirname "$0")/.." && pwd)"
cd "$here"
stamp="$(date +%Y%m%d-%H%M%S)"
backup_dir="${BACKUP_DIR:-$HOME/op-works-state-backups/$stamp}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# project | from address | to address   (one line per move)
moves='
homealert|vsphere_virtual_machine.security|module.security.vsphere_virtual_machine.this
homealert|cloudflare_record.security-vm|module.security.cloudflare_record.this
fleet|vsphere_virtual_machine.fleet|module.fleet.vsphere_virtual_machine.this
fleet|cloudflare_record.fleet-vm|module.fleet.cloudflare_record.this
fleet|module.sandbox|module.sandbox
shadetree|vsphere_virtual_machine.shadetree|module.shadetree.vsphere_virtual_machine.this
shadetree|cloudflare_record.shadetree-vm|module.shadetree.cloudflare_record.this
shadetree|vsphere_virtual_machine.stg-shadetree|module.stg-shadetree.vsphere_virtual_machine.this
shadetree|cloudflare_record.stg-shadetree-vm|module.stg-shadetree.cloudflare_record.this
platform|vsphere_virtual_machine.loadbalancer|module.lb.vsphere_virtual_machine.this
platform|cloudflare_record.loadbalancer|module.lb.cloudflare_record.this
platform|module.spike|module.spike
'
projects="homealert fleet shadetree platform"

say() { printf '%s\n' "$*"; }

say "== init (old root and project roots)"
terraform init -input=false >/dev/null
for p in $projects; do
  # Same provider versions as the old root, so the state's schema versions match.
  [ -f .terraform.lock.hcl ] && [ ! -f "projects/$p/.terraform.lock.hcl" ] && cp .terraform.lock.hcl "projects/$p/"
  terraform -chdir="projects/$p" init -input=false >/dev/null
done

say "== pull and back up"
mkdir -p "$backup_dir"
terraform state pull > "$work/old.tfstate"
cp "$work/old.tfstate" "$backup_dir/root-terraform-state.tfstate"
for p in $projects; do
  terraform -chdir="projects/$p" state pull > "$work/$p.pulled" || true
  cp "$work/$p.pulled" "$backup_dir/$p.tfstate"
  if [ -s "$work/$p.pulled" ] && [ -n "$(cd "$work" && terraform state list -state="$p.pulled" 2>/dev/null)" ]; then
    say "projects/$p already has resources in its state; refusing to continue. Backups: $backup_dir"
    exit 1
  fi
done
say "backups in $backup_dir"

# state mv with -state/-state-out works on local files only, so run it in the empty
# work directory, where there is no backend configuration.
cd "$work"
old_list="$(terraform state list -state=old.tfstate)"

has() { printf '%s\n' "$old_list" | grep -q -x -e "$1" -e "$1\..*" -e "$1\[.*"; }

say "== moves"
printf '%s\n' "$moves" | while IFS='|' read -r p from to; do
  [ -n "$p" ] || continue
  if has "$from"; then
    if $apply; then
      terraform state mv -lock=false -state=old.tfstate -state-out="$p.tfstate" "$from" "$to" >/dev/null
    fi
    say "  $p: $from -> $to"
  else
    say "  $p: $from not in state, skipped"
  fi
done

# Data sources of the old root's vSphere lookups; they are re-read in each project.
for d in $(printf '%s\n' "$old_list" | grep '^data\.vsphere_' || true); do
  $apply && terraform state rm -lock=false -state=old.tfstate "$d" >/dev/null
  say "  old root: drop $d"
done

if ! $apply; then
  say "== dry run only; nothing pushed. Run with --apply to do it."
  exit 0
fi

say "== push (projects first, then the old root)"
cd "$here"
for p in $projects; do
  if [ -f "$work/$p.tfstate" ]; then
    terraform -chdir="projects/$p" state push "$work/$p.tfstate"
    say "  pushed projects/$p"
  fi
done
terraform state push "$work/old.tfstate"
say "  pushed the old root"

say "== left in the old root (should be Shadetree SES and email only):"
terraform state list | sed 's/^/  /'
say "Now plan every project: for p in $projects; do bin/tf \$p plan; done"
