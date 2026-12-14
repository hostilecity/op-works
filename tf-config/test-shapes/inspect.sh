#!/usr/bin/env bash
# VM-ONE-SHAPE spike (#239): what to record from a state or a saved plan (docs/runbooks/vm-one-shape-spike.md).
# Needs terraform and jq. Prints a summary and writes the JSON beside it, for the issue and for the disk check's specs
# (the spec's test notes). The JSON is safe to post: it drops the plan's root variables (they hold the vSphere password
# and the Cloudflare token in plain text) and every extra_config (shape-created's guestinfo user data). The .tfplan and
# .tfstate files keep both: never post those.
#
#   ./inspect.sh state <root>              each VM's UUID, size, disks, ovf_deploy and datacenter_id; each record
#   ./inspect.sh plan <root> <plan file>   each change, move and import; for a VM update, what changes and the disk check
#
# <root> is today, one-shape, moved or forget; the plan file is the one plan -out wrote, under out/.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
mode=${1:?usage: inspect.sh state <root> | plan <root> <plan file>}
root=${2:?root: today, one-shape, moved or forget}
[ -d "$here/$root" ] || { echo "no such root: $root" >&2; exit 2; }
mkdir -p "$here/out"

# What may be posted: no root variables, no guestinfo.
redact() { jq 'del(.variables) | walk(if type == "object" then del(.extra_config) else . end)'; }

case "$mode" in
  state)
    json="$here/out/state-$root-$(date +%Y%m%d-%H%M%S).json"
    terraform -chdir="$here/$root" show -json | redact > "$json"
    echo "== state of $root (full JSON: ${json#"$here"/})"
    jq -r '
      [.values.root_module? // {} | recurse(.child_modules[]?) | .resources[]?] as $all
      | ($all[] | select(.type == "vsphere_virtual_machine") |
          "\(.address)\n  uuid \(.values.uuid)  cpus \(.values.num_cpus)  memory \(.values.memory)  imported \(.values.imported)\n" +
          "  ovf_deploy in state: \((.values.ovf_deploy // []) | length > 0)  datacenter_id: \(.values.datacenter_id // "" | if . == "" then "(none)" else . end)\n" +
          ((.values.disk // []) | map("  disk label \"\(.label)\"  size \(.size)  keep_on_remove \(.keep_on_remove)  thin \(.thin_provisioned)  uuid \(.uuid)") | join("\n"))),
        ($all[] | select(.type == "cloudflare_record") |
          "\(.address)\n  \(.values.hostname) -> \(.values.content)  import id \(.values.zone_id)/\(.values.id)")
    ' "$json"
    ;;
  plan)
    plan=${3:?plan file}
    plan="$(cd "$(dirname "$plan")" && pwd)/$(basename "$plan")" # terraform -chdir would read a relative path from the root
    json="${plan%.tfplan}.json"
    terraform -chdir="$here/$root" show -json "$plan" | redact > "$json"
    echo "== plan $(basename "$plan") in $root (full JSON: ${json#"$here"/})"
    jq -r '
      def verb: .change.actions | if . == ["no-op"] then "no change" elif . == ["create"] then "create"
        elif . == ["update"] then "update in place" elif . == ["delete"] then "DESTROY" elif . == ["forget"] then "forget"
        elif (index("create") != null and index("delete") != null) then "REPLACE" else join(",") end;
      def changed: [.change.before // {}, .change.after // {}, .change.after_unknown // {}] as [$b, $a, $u]
        | [($a | keys[]) as $k | select(($u[$k] // false) != true and $b[$k] != $a[$k]) | $k]
          + [($u | keys[]) as $k | select(($u[$k] | type) == "boolean" and $u[$k] == true) | "\($k) (known after apply)"];
      # The spec disk check: a VM update may change its disks only by a larger size of a disk with the same label.
      def diskcheck: [.change.before.disk // [], .change.after.disk // []] as [$b, $a]
        | if $b == $a then "disks unchanged"
          elif ($b | length) != ($a | length) then "REFUSED: \($b | length) disk(s) before, \($a | length) after"
          else [range(0; $b | length) as $i | $b[$i] as $o | $a[$i] as $n
                 | if $o.label != $n.label then "disk.\($i) relabelled \"\($o.label)\" -> \"\($n.label)\""
                   elif ($n.size // $o.size) < $o.size then "disk.\($i) shrunk \($o.size) -> \($n.size)"
                   else ([$n | keys[] as $k | select($k != "size" and $o[$k] != $n[$k]) | "disk.\($i).\($k) \($o[$k]) -> \($n[$k])"] | join(", "))
                   end | select(. != "")] as $why
            | if ($why | length) == 0 then "grow only: allowed (" + ([range(0; $b | length) as $i | "\"\($b[$i].label)\" \($b[$i].size) -> \($a[$i].size)"] | join(", ")) + ")"
              else "REFUSED: " + ($why | join("; ")) end
          end;
      (.resource_changes // [])[]
      | select(.change.actions != ["no-op"] or .previous_address != null or .change.importing != null)
      | "\(.address): \(verb)"
        + (if .previous_address then "  (moved from \(.previous_address))" else "" end)
        + (if .change.importing then "  (imported, id \(.change.importing.id))" else "" end)
        + (if .change.actions == ["update"] then "\n  changes: " + (changed | join(", ")) else "" end)
        + (if .type == "vsphere_virtual_machine" and (.change.actions == ["update"] or .change.actions == ["no-op"])
             then "\n  disk check: " + diskcheck else "" end)
        + (if .type == "vsphere_virtual_machine" and .change.actions == ["update"]
             then "\n  disks before: " + ((.change.before.disk // []) | map("\"\(.label)\" \(.size) GB uuid \(.uuid)") | join("; "))
                + "\n  disks after:  " + ((.change.after.disk // []) | map("\"\(.label)\" \(.size // "?") GB uuid \(.uuid // "?")") | join("; "))
             else "" end)
    ' "$json"
    jq -r '"Plan: \([.resource_changes[]? | select(.change.importing != null)] | length) to import, " +
           "\([.resource_changes[]? | select(.change.actions | index("create"))] | length) to add, " +
           "\([.resource_changes[]? | select(.change.actions == ["update"])] | length) to change, " +
           "\([.resource_changes[]? | select(.change.actions | index("delete"))] | length) to destroy, " +
           "\([.resource_changes[]? | select(.previous_address != null)] | length) moved."' "$json"
    ;;
  *)
    echo "usage: inspect.sh state <root> | plan <root> <plan file>" >&2
    exit 2
    ;;
esac
