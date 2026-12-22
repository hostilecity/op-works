#!/bin/bash
# The rename and volume-delete spike, one step per command: docs/runbooks/rename-and-volume-delete-spike.md.
#
# Each step plans, and applies only when the plan is exactly what the step expects: anything else stops it, with nothing
# applied. It uses this folder's own local state (out/) and fixed names, so it can't reach a real instance. What it
# finds goes in out/answers.txt, with no credential, plan or state in it. Runs with macOS's own bash 3.2.
set -euo pipefail
umask 077
export LC_ALL=C
cd "$(dirname "$0")"

KIT=$PWD
OUT=$KIT/out
ANSWERS=$OUT/answers.txt
CREDENTIALS=$KIT/../terraform.tfvars
VM=module.spike-new.vsphere_virtual_machine.this
RECORD='module.spike-new.cloudflare_record.this[0]'
VOLUME=vsphere_virtual_disk.spike-rename_data
export TF_PLUGIN_CACHE_DIR=$OUT/plugins TF_PLUGIN_CACHE_MAY_BREAK_DEPENDENCY_LOCK_FILE=1 TF_IN_AUTOMATION=1

say() { printf '\n%s\n' "$*"; }
# An address in an error is left out: the answers are pasted into an issue.
note() { printf '%s\n' "$*" | sed -E 's#https?://[^ "]*#<address>#g' | tee -a "$ANSWERS"; }
stop() {
  note "STOP  $STEP: $*"
  say "Stop here. Run ./spike.sh answers and paste what it prints."
  exit 1
}
# pass <what> <found> <expected>
check() { if [ "$2" = "$3" ]; then note "PASS  $STEP: $1"; else note "FAIL  $STEP: $1: found '$2', expected '$3'"; fi; }

# tf <stage> <command> [arguments]: terraform in one stage, with the shared values, the credentials and the spike's own.
tf() {
  local stage=$1 command=$2
  shift 2
  local files=(-var-file="$KIT/../shared.tfvars" -var-file="$CREDENTIALS" -var-file="$OUT/spike.tfvars")
  [ ! -f "$OUT/ubuntu.tfvars" ] || files+=(-var-file="$OUT/ubuntu.tfvars")
  terraform -chdir="$KIT/$stage" "$command" -input=false -no-color -compact-warnings "${files[@]}" "$@"
}
init() { terraform -chdir="$KIT/$1" init -input=false -no-color > "$OUT/init.log" 2>&1 || { tail -n 20 "$OUT/init.log"; stop "terraform init failed in $1"; }; }

# plan <stage> [arguments]: a saved plan, its shown JSON read once and never kept: it holds the credentials.
plan() {
  local stage=$1
  shift
  STAGE=$stage
  init "$stage"
  say "Planning..."
  tf "$stage" plan -out="$OUT/x.tfplan" "$@" > "$OUT/plan.log" 2>&1 || { grep -v '^$' "$OUT/plan.log" | tail -n 25; stop "the plan failed: $(first_error "$OUT/plan.log")"; }
  local json
  json=$(terraform -chdir="$KIT/$stage" show -json "$OUT/x.tfplan")
  CHANGES=$(jq -r '.resource_changes[]? | select(.mode == "managed" and .change.actions != ["no-op"]) | "\(.change.actions | join("+")) \(.address)"' <<< "$json" | sort)
  MOVED=$(jq -r '[.resource_changes[]? | select(.previous_address)] | length' <<< "$json")
  # The VM's settings that change, and its disks' labels before and after.
  SETTINGS=$(jq -r --arg vm "$VM" '[.resource_changes[]? | select(.address == $vm) | .change | . as $c | (($c.before // {}) + ($c.after // {}) | keys[]) as $k
    | select(($c.after_unknown // {})[$k] != true) | select(($c.before // {})[$k] != ($c.after // {})[$k]) | $k] | join(", ")' <<< "$json")
  LABELS=$(jq -r --arg vm "$VM" '.resource_changes[]? | select(.address == $vm) | .change | "\([.before.disk[]?.label] | join(", ")) -> \([.after.disk[]?.label] | join(", "))"' <<< "$json")
}
first_error() { grep -m 1 '^.*Error: ' "$1" | sed 's/^.*Error: //' || true; }

# expect <changes> [more it may also hold]: stops unless the plan is exactly that.
expect() {
  local missing extra
  missing=$(comm -23 <(printf '%s\n' "$1" | sort | grep . || true) <(printf '%s\n' "$CHANGES" | grep . || true))
  extra=$(comm -13 <(printf '%s\n%s\n' "$1" "${2:-}" | sort | grep . || true) <(printf '%s\n' "$CHANGES" | grep . || true))
  if [ -n "$missing$extra" ]; then
    stop "the plan isn't what this step expects, so nothing was applied. Missing: ${missing:-none}. Extra: ${extra:-none}. VM settings: ${SETTINGS:-none}. Disks: ${LABELS:-none}"
  fi
}
apply() {
  say "Applying..."
  set +e
  terraform -chdir="$KIT/$STAGE" apply -input=false -no-color "$OUT/x.tfplan" 2>&1 | tee "$OUT/apply.log" | grep -E 'Destroying|Creating\.\.\.|Modifying\.\.\.|complete after|Apply complete|Error:'
  APPLIED=${PIPESTATUS[0]}
  set -e
}
applied() { apply; [ "$APPLIED" = 0 ] || stop "the apply failed: $(first_error "$OUT/apply.log")"; }

address() { terraform -chdir="$KIT/$STAGE" output -raw address; }
on() {
  ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$OUT/known_hosts" -o LogLevel=ERROR \
    "engineer@$ADDRESS" sudo sh -s -- "$@" < "$KIT/guest.sh"
}
# Waits until the VM answers, on another boot than $1 when given.
answers_ssh() {
  local tries=0 boot
  say "Waiting for the VM..."
  while :; do
    boot=$(on boot 2> "$OUT/ssh.log" || true)
    if [ -n "$boot" ] && [ "$boot" != "${1:-}" ]; then BOOT=$boot; break; fi
    tries=$((tries + 1))
    [ "$tries" -lt 60 ] || stop "the VM didn't answer over SSH: $(tail -n 1 "$OUT/ssh.log")"
    sleep 5
  done
  tries=0
  while on facts | grep -Eq '^cloud-init=(.*(running|not run|not started))?$'; do
    tries=$((tries + 1))
    [ "$tries" -lt 60 ] || stop "cloud-init didn't finish"
    sleep 5
  done
}
fact() { sed -n "s/^$1=//p" <<< "$FACTS"; }
need() { [ -f "$OUT/done-$1" ] || { echo "Run ./spike.sh $1 first." >&2; exit 2; }; }
finish() { touch "$OUT/done-$STEP"; rm -f "$OUT/x.tfplan"; say "$STEP is done. Next: $1"; }
zone() { sed -n 's/^dns_zone *= *"\(.*\)"$/\1/p' "$OUT/spike.tfvars"; }
load() { STAGE=after ADDRESS=$(cat "$OUT/address"); }

boot_checks() {
  FACTS=$(on facts)
  check "$1: the hostname is spike-new" "$(fact hostname)" spike-new
  case $(fact hosts) in *spike-new*) note "PASS  $STEP: $1: it resolves its own name ($(fact hosts))" ;; *) note "FAIL  $STEP: $1: it resolves its own name as '$(fact hosts)'" ;; esac
  check "$1: the old name is gone from /etc/hosts" "$(fact 'old name in \/etc\/hosts')" 0
  check "$1: sudo has no warning" "$(fact 'sudo warning')" ""
  check "$1: cloud-init ends as it did at first boot" "$(fact cloud-init)" "$(cat "$OUT/cloud-init")"
}

setup() {
  local ova=${1:-} zone=${2:-}
  [ -f "$ova" ] || { echo "Usage: ./spike.sh setup /path/to/image.ova [DNS zone]" >&2; exit 2; }
  case $zone in *[!a-z0-9.-]*) echo "not a DNS zone: $zone" >&2; exit 2 ;; esac
  for tool in terraform jq ssh ${zone:+dig}; do command -v "$tool" > /dev/null || { echo "Install $tool first." >&2; exit 2; }; done
  [ -f "$CREDENTIALS" ] || { echo "tf-config/terraform.tfvars isn't here: copy it from your usual clone." >&2; exit 2; }
  [ ! -s "$OUT/spike.tfstate" ] || { echo "An earlier run left something: ./spike.sh clean first." >&2; exit 2; }
  mkdir -p "$OUT/plugins"
  rm -f "$OUT"/done-*
  ova="$(cd "$(dirname "$ova")" && pwd)/$(basename "$ova")"
  { printf 'image_ovf = "%s"\n' "$ova"; [ -z "$zone" ] || printf 'dns_zone = "%s"\n' "$zone"; } > "$OUT/spike.tfvars"
  { echo "Rename and volume-delete spike, $(date -u +%Y-%m-%d), commit $(git rev-parse --short HEAD)"
    echo "$(terraform version | head -n 1), image $(basename "$ova"), DNS $([ -n "$zone" ] && echo on || echo off)"; } > "$ANSWERS"
  touch "$OUT/done-setup"
  say "Ready. Next: ./spike.sh create"
}

create() {
  need setup
  plan before
  if [ -n "$CHANGES" ] || [ ! -s "$OUT/spike.tfstate" ]; then # else made already: an earlier try stopped at SSH
    expect "create module.spike-old.vsphere_virtual_machine.this
create module.spike-old.terraform_data.rebuild
create $VOLUME$([ -z "$(zone)" ] || printf '\ncreate module.spike-old.cloudflare_record.this[0]')"
    applied
  fi
  ADDRESS=$(address)
  printf '%s' "$ADDRESS" > "$OUT/address"
  rm -f "$OUT/known_hosts"
  answers_ssh
  on proof || stop "the volume isn't mounted at /srv/data"
  FACTS=$(on facts)
  check "the hostname is spike-old" "$(fact hostname)" spike-old
  check "the volume is mounted" "$(fact volume)" kept
  fact cloud-init > "$OUT/cloud-init"
  note "      cloud-init at first boot: $(fact cloud-init)"
}

rename() {
  need create; load
  BEFORE=$(on boot)
  plan after
  expect "update $VM$([ -z "$(zone)" ] || printf '\ndelete+create %s' "$RECORD")"
  check "only the VM's name changes" "$SETTINGS" name
  check "every resource moves to the new name" "$MOVED" "$([ -z "$(zone)" ] && echo 2 || echo 3)"
  [ "$SETTINGS" = name ] || stop "the VM's plan changes more than its name, so nothing was applied"
  applied
  plan after
  check "a second plan is empty" "$CHANGES" ""
  check "the VM didn't restart" "$(on boot)" "$BEFORE"
  check "the volume is still mounted" "$(on facts | sed -n 's/^volume=//p')" kept
  if [ -n "$(zone)" ]; then
    local server
    server=$(dig +short NS "$(zone)" | head -n 1)
    check "the new DNS name has the VM's address" "$(dig +short "spike-new-vm.$(zone)" "@$server")" "$ADDRESS"
    check "the old DNS name is gone" "$(dig +short "spike-old-vm.$(zone)" "@$server")" ""
  fi
}

firewall() {
  need rename
  plan fw-before
  expect 'create opnsense_firewall_alias.hosts["spike-old"]
create opnsense_firewall_alias.ports["spike-old/https"]
create opnsense_firewall_filter.targets["t000001"]'
  applied
  plan fw-after
  expect 'update opnsense_firewall_alias.hosts["spike-new"]
update opnsense_firewall_alias.ports["spike-new/https"]
update opnsense_firewall_filter.targets["t000001"]'
  applied
  date +%H:%M:%S > "$OUT/firewall-time"
  plan fw-after
  check "aliases and rule renamed in place, and a second plan is empty" "$CHANGES" ""
  note "      renamed at $(cat "$OUT/firewall-time")"
}

restarts() { # the hostname, then two restarts
  local keys n
  on hostname
  FACTS=$(on facts)
  keys=$(fact 'host keys')
  boot_checks "before a restart"
  for n in 1 2; do
    BOOT=$(on boot)
    say "Restart $n of 2..."
    ssh -o BatchMode=yes -o UserKnownHostsFile="$OUT/known_hosts" -o LogLevel=ERROR "engineer@$ADDRESS" sudo systemctl reboot || true
    answers_ssh "$BOOT"
    boot_checks "after restart $n"
    check "after restart $n: the SSH host keys are the same" "$(fact 'host keys')" "$keys"
    check "after restart $n: the volume is mounted" "$(fact volume)" kept
  done
}
hostname_step() { need rename; load; restarts; }

rebuild() {
  need hostname; load
  plan after -var rebuild=1
  if [ -n "$CHANGES" ]; then # else rebuilt already: an earlier try stopped at SSH
    expect "delete+create $VM
update module.spike-new.terraform_data.rebuild" "update $RECORD"
    applied
  fi
  ADDRESS=$(address)
  printf '%s' "$ADDRESS" > "$OUT/address"
  rm -f "$OUT/known_hosts" # a new system disk: new host keys
  answers_ssh
  FACTS=$(on facts)
  check "the hostname is spike-new" "$(fact hostname)" spike-new
  check "the old name isn't in /etc/hosts" "$(fact 'old name in \/etc\/hosts')" 0
  check "the volume came back with its data" "$(fact volume)" kept
}

AFTER=(after -var rebuild=1)
# The volume there and attached, whatever the last test left.
with_volume() {
  plan "${AFTER[@]}" -var keep_image=false
  if [ -n "$CHANGES" ]; then
    expect "update $VM" "create $VOLUME"
    applied
    plan "${AFTER[@]}" -var keep_image=false
    expect ""
  fi
}
volume_file() { terraform -chdir="$KIT/$STAGE" state list | grep -cxF "$VOLUME" || true; }
order() { grep -E "^($VOLUME: Destroying|$VOLUME: Destruction complete|$VM: Modifying|$VM: Modifications complete)" "$OUT/apply.log" | sed -E 's/^(module\.spike-new\.)?(vsphere_[a-z_]+)[^:]*: ([A-Za-z]+ ?[a-z]*).*/\2 \3/' | paste -sd '>' - | sed 's/>/ > /g'; }

plans() {
  need rebuild; load
  plan "${AFTER[@]}" -var attached=false
  note "      with the image in the file, taking the volume off plans: ${CHANGES:-nothing}; disks ${LABELS:-none}"
  plan "${AFTER[@]}" -var keep_image=false
  note "      dropping the image from the file plans: ${CHANGES:-nothing}"
  if [ -n "$CHANGES" ]; then by_hand_next "dropping the image changes the VM"; fi
  plan "${AFTER[@]}" -var keep_image=false -var attached=false
  note "      without the image, taking the volume off plans: ${CHANGES:-nothing}; disks ${LABELS:-none}"
  case $LABELS in
    *"-> disk0, <remove, keep disk>") note "PASS  $STEP: without the image, Terraform detaches the volume" ;;
    *) by_hand_next "without the image, Terraform still doesn't detach the volume" ;;
  esac
}
by_hand_next() {
  note "FAIL  $STEP: $1"
  touch "$OUT/done-plans" "$OUT/by-hand"
  rm -f "$OUT/x.tfplan"
  say "Skip together, two and cbd. Next: ./spike.sh by-hand"
  exit 0
}
detaches() { need plans; [ ! -f "$OUT/by-hand" ] || { echo "Skip this one: run ./spike.sh by-hand." >&2; exit 2; }; load; }

together() {
  detaches
  with_volume
  on unmount
  plan gone
  expect "delete $VOLUME
update $VM"
  apply
  note "      order: $(order)"
  if [ "$APPLIED" = 0 ]; then
    note "FAIL  $STEP: the file was deleted with the VM running: ESXi's lock didn't stop it"
  else
    note "      it failed with: $(first_error "$OUT/apply.log")"
    plan "${AFTER[@]}" -var keep_image=false
    check "after the failure nothing had changed" "$CHANGES" ""
  fi
  check "the VM's disks" "$(on disks)" "$([ "$APPLIED" = 0 ] && echo 1 || echo 2)"
}

two() {
  detaches
  with_volume
  on unmount
  BEFORE=$(on boot)
  plan "${AFTER[@]}" -var keep_image=false -var attached=false
  expect "update $VM"
  applied
  check "the first apply took the disk off" "$(on disks)" 1
  plan "${AFTER[@]}" -var keep_image=false -var attached=false
  check "its file is still there, and a second plan is empty" "$CHANGES" ""
  plan gone
  expect "delete $VOLUME"
  applied
  check "the second apply deleted the file" "$(volume_file)" 0
  check "the VM didn't restart" "$(on boot)" "$BEFORE"
}

cbd() {
  detaches
  with_volume
  on unmount
  BEFORE=$(on boot)
  plan cbd
  expect ""
  applied
  check "setting create_before_destroy alone reaches the state" "$(terraform -chdir="$KIT/cbd" state pull | jq -r '[.resources[] | select(.type == "vsphere_virtual_disk") | .instances[].create_before_destroy // false][0]')" true
  plan gone
  expect "delete $VOLUME
update $VM"
  apply
  note "      order: $(order)"
  check "the delete worked in one apply" "$APPLIED" 0
  [ "$APPLIED" = 0 ] || note "      it failed with: $(first_error "$OUT/apply.log")"
  check "the disk is off the VM" "$(on disks)" 1
  check "the VM didn't restart" "$(on boot)" "$BEFORE"
}

by_hand() {
  need plans; load
  on unmount
  cat <<'TEXT'

In ESXi's host client:
  1. Virtual Machines, spike-new, Edit.
  2. Hard disk 2: press the X on its row.
  3. Leave "Delete files from datastore" OFF.
  4. Save.
TEXT
  read -r -p "Then press Enter here. " _
  check "the disk is off the VM" "$(on disks)" 1
  plan "${AFTER[@]}" -var attached=false
  check "Terraform has nothing left to do on the VM" "$CHANGES" ""
  [ -z "$CHANGES" ] || stop "it plans something else: $CHANGES"
  plan gone -var keep_image=true
  expect "delete $VOLUME"
  applied
  check "the file was deleted" "$(volume_file)" 0
}

clean() {
  local stage
  mkdir -p "$OUT"
  if [ -s "$OUT/firewall.tfstate" ]; then
    init fw-after
    tf fw-after destroy -auto-approve > "$OUT/clean.log" 2>&1 || { tail -n 20 "$OUT/clean.log"; stop "the firewall's clean-up failed"; }
  fi
  if [ -s "$OUT/spike.tfstate" ]; then
    init after
    stage=after
    if terraform -chdir="$KIT/after" state list | grep -q '^module\.spike-old\.'; then stage=before; init before; fi
    say "Removing the VM and its volume..."
    tf "$stage" destroy -auto-approve -refresh=true > "$OUT/clean.log" 2>&1 || { tail -n 20 "$OUT/clean.log"; stop "the clean-up failed: $(first_error "$OUT/clean.log")"; }
  fi
  note "PASS  clean: everything the spike made is gone"
  # The state, plans and logs go; the answers stay.
  find "$OUT" -mindepth 1 -maxdepth 1 ! -name answers.txt ! -name plugins ! -name spike.tfvars -exec rm -rf {} +
  say "Clean. Next: ./spike.sh answers"
}

ubuntu() {
  local ova=${1:-}
  [ -f "$ova" ] || { echo "Usage: ./spike.sh ubuntu /path/to/ubuntu.ova" >&2; exit 2; }
  [ -f "$OUT/spike.tfvars" ] || { echo "Run ./spike.sh setup first." >&2; exit 2; }
  [ ! -s "$OUT/spike.tfstate" ] || { echo "Run ./spike.sh clean first." >&2; exit 2; }
  ova="$(cd "$(dirname "$ova")" && pwd)/$(basename "$ova")"
  printf 'image_ovf = "%s"\nguest_id = "ubuntu64Guest"\n' "$ova" > "$OUT/ubuntu.tfvars"
  touch "$OUT/done-setup"
  create
  restarts
  clean
  note "PASS  ubuntu: ran on $(basename "$ova")"
}

STEP=${1:-}
[ $# -eq 0 ] || shift
case $STEP in
  setup) setup "$@" ;;
  create) create; finish "./spike.sh rename" ;;
  rename) rename; finish "./spike.sh firewall, or ./spike.sh hostname to skip OPNsense" ;;
  firewall) firewall; finish "the look at OPNsense in the runbook, then ./spike.sh hostname" ;;
  hostname) hostname_step; finish "./spike.sh rebuild" ;;
  rebuild) rebuild; finish "./spike.sh plans" ;;
  plans) plans; finish "./spike.sh together" ;;
  together) together; finish "./spike.sh two" ;;
  two) two; finish "./spike.sh cbd" ;;
  cbd) cbd; finish "./spike.sh clean" ;;
  by-hand) by_hand; finish "./spike.sh clean" ;;
  clean) clean ;;
  ubuntu) ubuntu "$@" ;;
  answers) echo '```'; cat "$ANSWERS"; echo '```' ;;
  *) echo "Steps: setup create rename [firewall] hostname rebuild plans together two cbd clean answers [ubuntu]" >&2; exit 2 ;;
esac
