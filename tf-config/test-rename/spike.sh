#!/bin/bash
# The rename and volume-delete spike, one step per command: docs/runbooks/rename-and-volume-delete-spike.md. And the
# volume detach spike, with steps of its own (detach.sh): docs/runbooks/volume-detach-spike.md.
#
# Each step plans, and applies only when the plan is exactly what the step expects: anything else stops it, with nothing
# applied. It uses this folder's own local state (out/) and fixed names, so it can't reach a real instance. What it
# finds goes in out/answers.txt, with no credential, plan or state in it. Runs with macOS's own bash 3.2.
# Anything TF_ left in this shell (a workspace, arguments, variables) would steer Terraform. Before set -u, which old
# bash applies to an empty list.
# shellcheck disable=SC2086 # names, one word each
unset ${!TF_@}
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
# URLs and IP addresses, but for 127.x, are left out: the answers are pasted into an issue.
note() { printf '%s\n' "$*" | sed -E -e 's#https?://[^ "]*#<address>#g' -e 's/([^0-9.]|^)127\./\1@LO@/g' -e 's/([0-9]{1,3}\.){3}[0-9]{1,3}/<ip>/g' -e 's/@LO@/127./g' | tee -a "$ANSWERS"; }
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
  json=$(terraform -chdir="$KIT/$stage" show -json "$OUT/x.tfplan" 2> /dev/null) || stop "the plan couldn't be read, so nothing was applied"
  jq -e '(.format_version | type == "string") and (.resource_changes | type == "array")' <<< "$json" > /dev/null 2>&1 ||
    stop "the plan isn't in the form this script reads, so nothing was applied"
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
# run <log> <command...>: Terraform changing something. It writes straight to the log, never into a pipe: Ctrl-C would
# break the pipe, and Terraform would die before it saved its state. tail only shows the log. With Ctrl-C, Terraform
# stops by itself once what it is doing is done, and this waits for it. out/changing stays when it didn't end as it
# should, so clean keeps the state.
run() {
  local log=$1 interrupted=
  shift
  : > "$log"
  touch "$OUT/changing"
  tail -n +1 -f "$log" &
  TAIL=$!
  trap 'interrupted=yes' INT
  RAN=0
  "$@" > "$log" 2>&1 || RAN=$?
  trap 'exit 130' INT
  sleep 1
  no_tail
  if [ -n "$interrupted" ]; then stop "Ctrl-C was pressed while Terraform was changing something"; fi
  if [ "$RAN" -lt 126 ]; then rm -f "$OUT/changing"; fi
}
no_tail() {
  [ -n "$TAIL" ] || return 0
  kill "$TAIL" 2> /dev/null || true
  wait "$TAIL" 2> /dev/null || true
  TAIL=
}
apply() {
  say "Applying. Don't press Ctrl-C or close this window."
  run "$OUT/apply.log" terraform -chdir="$KIT/$STAGE" apply -input=false -no-color "$OUT/x.tfplan"
  APPLIED=$RAN
}
applied() { apply; [ "$APPLIED" = 0 ] || stop "the apply failed: $(first_error "$OUT/apply.log")"; }

address() { terraform -chdir="$KIT/$STAGE" output -raw address; }
on() { over_ssh "$KIT/guest.sh" "$@"; }
# over_ssh <script> [arguments]: a script of this repository, run on the VM as root.
over_ssh() {
  local script=$1
  shift
  ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="\"$OUT/known_hosts\"" -o LogLevel=ERROR \
    "engineer@$ADDRESS" sudo sh -s -- "$@" < "$script"
}
# ask <what>: its answer in GOT, or stops.
ask() { GOT=$(on "$@" 2> "$OUT/ssh.log") || stop "the VM didn't answer over SSH ($1): $(tail -n 1 "$OUT/ssh.log")"; }
facts() { ask facts; FACTS=$GOT; }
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
  while :; do
    FACTS=$(on facts 2> "$OUT/ssh.log") || FACTS=
    case $(fact cloud-init) in "" | *running* | *"not run"* | *"not started"*) ;; *) break ;; esac
    tries=$((tries + 1))
    [ "$tries" -lt 60 ] || stop "cloud-init didn't finish"
    sleep 5
  done
}
fact() { sed -n "s/^$1=//p" <<< "$FACTS"; }
# Whether a state here holds anything. One that can't be read may.
holds() { [ -s "$OUT/$1.tfstate" ] && ! jq -e '.resources | length == 0' "$OUT/$1.tfstate" > /dev/null 2>&1; }
# Whether Terraform may have made something that its state doesn't say.
doubt() {
  local left
  if [ -e "$OUT/changing" ] || [ -e "$OUT/unsure" ]; then return 0; fi
  for left in "$KIT"/*/errored.tfstate; do [ ! -e "$left" ] || return 0; done
  return 1
}
# Before anything is made: nothing of the spike's names exists, as far as this can see. The volume's folder and the
# firewall's aliases are on the runbook's list.
look() {
  local name
  init look
  for name in spike-old spike-new; do
    say "Looking for $name..."
    if tf look plan -var name="$name" > "$OUT/look.log" 2>&1; then stop "$name is on the host already, so nothing was made"; fi
    grep -Eq "error fetching virtual machine: .*not found" "$OUT/look.log" || stop "couldn't tell whether $name is on the host, so nothing was made: $(first_error "$OUT/look.log")"
  done
  [ -n "$(zone)" ] || return 0
  for name in spike-old-vm spike-new-vm; do
    record "$name"
    [ "$FOUND" = none ] || stop "the DNS record $name exists already, or couldn't be looked up ($FOUND), so nothing was made"
  done
}
# record <name>: what the zone's own server has for it, in FOUND: none, the VM's address, or something else.
record() {
  local server found
  FOUND="no answer"
  server=$(dig +short NS "$(zone)" 2> /dev/null | sed -n 1p) || return 0
  case $server in "" | ";"*) return 0 ;; esac
  found=$(dig +short "$1.$(zone)" "@$server" 2> /dev/null) || return 0
  case $found in
    "") FOUND=none ;;
    ";"*) ;;
    "${ADDRESS:-no address yet}") FOUND="the VM's address" ;;
    *) FOUND="something else" ;;
  esac
}
need() { [ -f "$OUT/done-$1" ] || { echo "Run ./spike.sh $1 first." >&2; exit 2; }; }
finish() { touch "$OUT/done-$STEP"; rm -f "$OUT/x.tfplan"; say "$STEP is done. Next: $1"; }
zone() { sed -n 's/^dns_zone *= *"\(.*\)"$/\1/p' "$OUT/spike.tfvars"; }
load() { STAGE=after ADDRESS=$(cat "$OUT/address"); }

boot_checks() {
  facts
  check "$1: the hostname is spike-new" "$(fact hostname)" spike-new
  case $(fact hosts) in *spike-new*) note "PASS  $STEP: $1: it resolves its own name" ;; *) note "FAIL  $STEP: $1: it resolves its own name as '$(fact hosts)'" ;; esac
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
  if holds spike || holds firewall || doubt; then echo "An earlier run left something: ./spike.sh clean first." >&2; exit 2; fi
  mkdir -p "$OUT/plugins"
  rm -f "$OUT"/done-*
  ova="$(cd "$(dirname "$ova")" && pwd)/$(basename "$ova")"
  { printf 'image_ovf = "%s"\n' "$ova"; [ -z "$zone" ] || printf 'dns_zone = "%s"\n' "$zone"; } > "$OUT/spike.tfvars"
  { echo "Throwaway VM spike, $(date -u +%Y-%m-%d), commit $(git rev-parse --short HEAD)"
    echo "$(terraform version | sed -n 1p), image $(basename "$ova"), DNS $([ -n "$zone" ] && echo on || echo off)"; } > "$ANSWERS"
  touch "$OUT/done-setup"
  say "Ready. Next: ./spike.sh create, or ./spike.sh volumes for the volume detach spike"
}

create() {
  need setup
  if ! holds spike; then look; fi
  plan before
  if [ -n "$CHANGES" ] || [ ! -s "$OUT/spike.tfstate" ]; then # else made already: an earlier try stopped at SSH
    expect "create module.spike-old.vsphere_virtual_machine.this
create module.spike-old.terraform_data.rebuild
create $VOLUME$([ -z "$(zone)" ] || printf '\ncreate module.spike-old.cloudflare_record.this[0]')"
    applied
  fi
  ADDRESS=$(address) || stop "Terraform has no address for the VM"
  printf '%s' "$ADDRESS" > "$OUT/address"
  rm -f "$OUT/known_hosts"
  answers_ssh
  on proof 2> "$OUT/ssh.log" || stop "the volume isn't mounted at /srv/data"
  facts
  check "the hostname is spike-old" "$(fact hostname)" spike-old
  check "the volume is mounted" "$(fact volume)" kept
  fact cloud-init > "$OUT/cloud-init"
  note "      cloud-init at first boot: $(fact cloud-init)"
}

rename() {
  need create; load
  ask boot; BEFORE=$GOT
  plan after
  expect "update $VM$([ -z "$(zone)" ] || printf '\ndelete+create %s' "$RECORD")"
  check "only the VM's name changes" "$SETTINGS" name
  check "every resource moves to the new name" "$MOVED" "$([ -z "$(zone)" ] && echo 2 || echo 3)"
  [ "$SETTINGS" = name ] || stop "the VM's plan changes more than its name, so nothing was applied"
  applied
  plan after
  check "a second plan is empty" "$CHANGES" ""
  ask boot
  check "the VM didn't restart" "$GOT" "$BEFORE"
  facts
  check "the volume is still mounted" "$(fact volume)" kept
  if [ -n "$(zone)" ]; then
    record spike-new-vm
    check "the new DNS name has the VM's address" "$FOUND" "the VM's address"
    record spike-old-vm
    check "the old DNS name is gone" "$FOUND" none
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
  ask hostname
  facts
  keys=$(fact 'host keys')
  boot_checks "before a restart"
  for n in 1 2; do
    ask boot; BOOT=$GOT
    say "Restart $n of 2..."
    ask reboot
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
  ADDRESS=$(address) || stop "Terraform has no address for the VM"
  printf '%s' "$ADDRESS" > "$OUT/address"
  rm -f "$OUT/known_hosts" # a new system disk: new host keys
  answers_ssh
  facts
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
  ask unmount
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
  ask disks
  check "the VM's disks" "$GOT" "$([ "$APPLIED" = 0 ] && echo 1 || echo 2)"
}

two() {
  detaches
  with_volume
  ask unmount
  ask boot; BEFORE=$GOT
  plan "${AFTER[@]}" -var keep_image=false -var attached=false
  expect "update $VM"
  applied
  ask disks
  check "the first apply took the disk off" "$GOT" 1
  plan "${AFTER[@]}" -var keep_image=false -var attached=false
  check "its file is still there, and a second plan is empty" "$CHANGES" ""
  plan gone
  expect "delete $VOLUME"
  applied
  check "the second apply deleted the file" "$(volume_file)" 0
  ask boot
  check "the VM didn't restart" "$GOT" "$BEFORE"
}

cbd() {
  detaches
  with_volume
  ask unmount
  ask boot; BEFORE=$GOT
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
  ask disks
  check "the disk is off the VM" "$GOT" 1
  ask boot
  check "the VM didn't restart" "$GOT" "$BEFORE"
}

by_hand() {
  need plans; load
  ask unmount
  cat <<'TEXT'

In ESXi's host client:
  1. Virtual Machines, spike-new, Edit.
  2. Hard disk 2: press the X on its row.
  3. Leave "Delete files from datastore" OFF.
  4. Save.
TEXT
  read -r -p "Then press Enter here. " _
  ask disks
  check "the disk is off the VM" "$GOT" 1
  plan "${AFTER[@]}" -var attached=false
  check "Terraform has nothing left to do on the VM" "$CHANGES" ""
  [ -z "$CHANGES" ] || stop "it plans something else: $CHANGES"
  plan gone -var keep_image=true
  expect "delete $VOLUME"
  applied
  check "the file was deleted" "$(volume_file)" 0
}

clean() {
  local stage held
  [ -d "$OUT/plugins" ] || { echo "There is nothing here to clean: the kit was never set up." >&2; exit 2; }
  if doubt; then touch "$OUT/unsure"; fi
  if holds firewall; then
    init fw-after
    say "Removing the firewall's aliases and rule..."
    run "$OUT/clean.log" tf fw-after destroy -auto-approve
    if [ "$RAN" != 0 ] || holds firewall; then stop "the firewall's clean-up failed: $(first_error "$OUT/clean.log")"; fi
  fi
  if holds spike; then
    init after
    stage=after
    held=$(terraform -chdir="$KIT/after" state list) || stop "the spike's state couldn't be read"
    case $held in
      *module.spike-old.*) stage=before; init before ;;
      *vsphere_virtual_disk.spike-rename_keep*) stage=detach; init detach ;;
    esac
    say "Removing the VM and its volume..."
    run "$OUT/clean.log" tf "$stage" destroy -auto-approve
    if [ "$RAN" != 0 ] || holds spike; then stop "the clean-up failed: $(first_error "$OUT/clean.log")"; fi
  fi
  if [ -e "$OUT/unsure" ]; then
    rm -f "$OUT/x.tfplan"
    note "      clean: everything in the spike's state is gone, but a step was cut short, so something may be left. The state files are kept"
    say "Now look in ESXi's host client. If spike-old or spike-new is there, follow \"Remove it by hand\" in the runbook. If neither is, still do its steps 4 to 7: something else of the spike may be left."
    return 0
  fi
  note "PASS  clean: everything in the spike's state is gone"
  # The state, plans and logs go; the answers stay.
  find "$OUT" -mindepth 1 -maxdepth 1 ! -name answers.txt ! -name plugins ! -name spike.tfvars ! -name lock -exec rm -rf {} +
  say "Now look in ESXi's host client: neither spike-old nor spike-new may be listed. If one is, follow \"Remove it by hand\" in the runbook. Then: ./spike.sh answers"
}

ubuntu() {
  local ova=${1:-}
  [ -f "$ova" ] || { echo "Usage: ./spike.sh ubuntu /path/to/ubuntu.ova" >&2; exit 2; }
  [ -f "$OUT/spike.tfvars" ] || { echo "Run ./spike.sh setup first." >&2; exit 2; }
  if holds spike || holds firewall || doubt; then echo "Run ./spike.sh clean first." >&2; exit 2; fi
  ova="$(cd "$(dirname "$ova")" && pwd)/$(basename "$ova")"
  printf 'image_ovf = "%s"\nguest_id = "ubuntu64Guest"\n' "$ova" > "$OUT/ubuntu.tfvars"
  touch "$OUT/done-setup"
  create
  restarts
  clean
  note "PASS  ubuntu: ran on $(basename "$ova")"
}

. "$KIT/detach.sh"

STEP=${1:-}
[ $# -eq 0 ] || shift
TAIL=
trap 'exit 130' INT
trap '' HUP # a closed window doesn't end Terraform before it saves its state
trap ':' TERM # nor does a kill of this script. Not '': tail would inherit that, and no_tail couldn't stop it
case $STEP in
  answers | "") ;;
  *)
    # One step at a time: two would write one state.
    mkdir -p "$OUT"
    if ! mkdir "$OUT/lock" 2> /dev/null; then
      echo "Another step is running. If none is (the Mac restarted, or a window was closed): rmdir '$OUT/lock'" >&2
      exit 2
    fi
    trap 'sign_out; no_tail; rmdir "$OUT/lock" 2> /dev/null || true' EXIT
    # Keeps the Mac awake until this step ends.
    if command -v caffeinate > /dev/null; then caffeinate -i -w $$ & fi
    ;;
esac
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
  volumes) volumes; finish "./spike.sh detach" ;;
  detach) detach; if [ -f "$OUT/done-attach" ]; then finish "./spike.sh delete"; else finish "./spike.sh attach, or ./spike.sh delete to skip it"; fi ;;
  attach) attach; finish "./spike.sh detach once more" ;;
  delete) delete; finish "./spike.sh clean" ;;
  clean) clean ;;
  ubuntu) ubuntu "$@" ;;
  answers) [ -f "$ANSWERS" ] || { echo "No answers yet." >&2; exit 2; }; echo '```'; cat "$ANSWERS"; echo '```' ;;
  *) echo "Steps: setup create rename [firewall] hostname rebuild plans together two cbd clean answers [ubuntu]. Or: setup volumes detach [attach detach] delete clean answers" >&2; exit 2 ;;
esac
