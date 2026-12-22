# shellcheck shell=bash
# The detach steps of ./spike.sh: volumes, detach, attach and delete (docs/runbooks/volume-detach-spike.md). A volume is
# taken off a running VM through the vSphere API, as the console's worker would, and Terraform is asked what it makes of it.
#
# The host is asked over the same API as the worker (/sdk), signed in as the console's own ESXi user, with the
# certificate checked first. The one request that changes anything is detach.xml. It removes one disk, found by its exact
# file on the spike's own VM, and never asks for the file to be deleted. The password is typed, never kept, and never on a command
# line. Read by spike.sh, whose helpers it uses.
# shellcheck disable=SC2034,SC2153,SC2154 # spike.sh's variables

KEEP=vsphere_virtual_disk.spike-rename_keep
TARGET="[datastore1] volumes/spike-rename/data.vmdk"
TARGET_LINE='^([^ ]+ ){6}\[datastore1\] volumes/spike-rename/data\.vmdk$' # its line in DISKS, whole
REMOVE_DISK=VirtualMachine.Config.RemoveDisk
# Exported in the shell this was started from, they would reach every program run here.
export -n COOKIE SESSION HEADERS ANSWER
ROLE=$KIT/../../ansible/roles/volumes/files # the console's own mount and unmount
COOKIE=
BLANK_LINE=$'\n\n'

# setting <name>: a plain value in terraform.tfvars.
setting() { sed -n -E "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\"([^\"\\\\]*)\"[[:space:]]*(#.*)?\$/\1/p" "$CREDENTIALS" | tail -n 1; }
escape() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
xml() { xmllint --xpath "$1" - <<< "$ANSWER" 2> /dev/null || true; }
# el <name>: an element of that name, whatever its namespace.
el() { printf '*[local-name()="%s"]' "$1"; }
first() { xml "string(//$(el "$1"))"; }

# soap <request>: the host's answer in ANSWER, or what went wrong in FAULT. The request and the session go through pipes.
soap() {
  local code
  FAULT=
  ANSWER=$(printf '%s' "<?xml version=\"1.0\" encoding=\"UTF-8\"?><soapenv:Envelope xmlns:soapenv=\"http://schemas.xmlsoap.org/soap/envelope/\" xmlns:vim25=\"urn:vim25\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\"><soapenv:Body>$1</soapenv:Body></soapenv:Envelope>" |
    curl -q -sS --noproxy '*' --connect-timeout 10 --max-time 60 "${TLS[@]}" -i -w '%{http_code}' -H 'Expect:' -H 'Content-Type: text/xml; charset=utf-8' \
      -H 'SOAPAction: urn:vim25/6.5' -K <(printf 'header = "Cookie: %s"\n' "$COOKIE") --data-binary @- "https://$SERVER/sdk" 2> /dev/null) || {
    FAULT="the host didn't answer"
    ANSWER=
    return 0
  }
  code=${ANSWER:$((${#ANSWER} - 3))}
  ANSWER=$(printf '%s' "$ANSWER" | tr -d '\r')
  HEADERS=${ANSWER%%"$BLANK_LINE"*}
  ANSWER=${ANSWER#*"$BLANK_LINE"}
  ANSWER=${ANSWER%???}
  [ "$code" = 200 ] || FAULT="HTTP $code: $(first faultstring)$(permission)"
}
# The permission a refusal names.
permission() {
  local name
  name=$(first privilegeId)
  [ -z "$name" ] || printf ' (it needs %s)' "$name"
}
must() { soap "$1"; [ -z "$FAULT" ] || stop "the host refused $2: $FAULT"; }

# properties <type> <object> <property>...
properties() {
  local type=$1 object=$2 paths=
  shift 2
  paths=$(printf '<vim25:pathSet>%s</vim25:pathSet>' "$@")
  must "<vim25:RetrievePropertiesEx><vim25:_this type=\"PropertyCollector\">$COLLECTOR</vim25:_this><vim25:specSet><vim25:propSet><vim25:type>$type</vim25:type>$paths</vim25:propSet><vim25:objectSet><vim25:obj type=\"$type\">$object</vim25:obj></vim25:objectSet></vim25:specSet><vim25:options/></vim25:RetrievePropertiesEx>" "to be read"
}
property() { xml "string(//$(el propSet)[$(el name)=\"$1\"]/$(el val))"; }

# Which certificate the host must show: one this Mac trusts, or the one the console's settings name.
certificate() {
  local pem print answer refused=0
  TLS=(--proto '=https')
  if curl -q -sS --noproxy '*' --connect-timeout 10 --max-time 30 "${TLS[@]}" -o /dev/null "https://$SERVER/" 2> /dev/null; then return 0; fi
  pem=$(openssl s_client -connect "$SERVER:443" -servername "$SERVER" < /dev/null 2> /dev/null | openssl x509 2> /dev/null) || pem=
  [ -n "$pem" ] || stop "couldn't read the host's certificate: is the VPN on?"
  print=$(openssl x509 -noout -fingerprint -sha256 <<< "$pem" | sed 's/^.*=//')
  if [ "$(cat "$OUT/certificate" 2> /dev/null)" != "$print" ]; then
    say "The host's certificate: $print"
    read -r -p "Is that the fingerprint in the console, Settings, Integrations, ESXi host? Type yes: " answer
    [ "$answer" = yes ] || stop "the host's certificate wasn't confirmed, so no password was sent"
    printf '%s' "$print" > "$OUT/certificate"
  fi
  # -k only leaves out who signed it: curl still refuses any other key than this one, before it sends anything.
  TLS+=(-k --pinnedpubkey "sha256//$(openssl x509 -noout -pubkey <<< "$pem" | openssl pkey -pubin -outform der 2> /dev/null | openssl dgst -sha256 -binary | openssl enc -base64)")
  # And that this Mac's curl does refuse one: a key that can't be the host's must end in its error 90.
  curl -q -sS --noproxy '*' --connect-timeout 10 --max-time 30 --proto '=https' -k --pinnedpubkey "sha256//AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=" -o /dev/null "https://$SERVER/" 2> /dev/null || refused=$?
  [ "$refused" = 90 ] || stop "this Mac's curl didn't refuse a wrong certificate (it ended with $refused, not 90), so no password was asked for"
}

sign_in() {
  local user password
  export -n user password
  SERVER=$(setting vsphere_server)
  case $SERVER in "" | *[!A-Za-z0-9.-]*) echo "terraform.tfvars has no plain vsphere_server = \"...\" line." >&2; exit 2 ;; esac
  certificate
  user=$(cat "$OUT/console-user" 2> /dev/null || true)
  if [ -z "$user" ]; then
    say "Sign in as the console itself. Its user is in the console: Settings, Integrations, ESXi host."
    read -r -p "User: " user
  fi
  case $user in "" | root) stop "that isn't the console's user, so nothing was tried" ;; esac
  read -r -s -p "$user's password: " password
  echo
  must '<vim25:RetrieveServiceContent><vim25:_this type="ServiceInstance">ServiceInstance</vim25:_this></vim25:RetrieveServiceContent>' "the first question"
  COLLECTOR=$(first propertyCollector) SEARCH=$(first searchIndex) FOLDER=$(first rootFolder) AUTHORIZATION=$(first authorizationManager) SESSIONS=$(first sessionManager)
  note "      $(first fullName)"
  soap "<vim25:Login><vim25:_this type=\"SessionManager\">$SESSIONS</vim25:_this><vim25:userName>$(escape "$user")</vim25:userName><vim25:password>$(escape "$password")</vim25:password></vim25:Login>"
  password=
  if [ -n "$FAULT" ]; then
    rm -f "$OUT/console-user"
    say "The host refused the sign-in: ${FAULT%.}. Nothing was changed: check the user and password, then run this again."
    exit 1
  fi
  COOKIE=$(sed -n 's/^[Ss][Ee][Tt]-[Cc][Oo][Oo][Kk][Ii][Ee]: *\(vmware_soap_session=[^;]*\).*/\1/p' <<< "$HEADERS" | sed -n 1p | sed 's/"/\\"/g')
  SESSION=$(xml "string(//$(el returnval)/$(el key))")
  [ -n "$COOKIE" ] || stop "the host gave no session"
  printf '%s' "$user" > "$OUT/console-user"
}
sign_out() {
  [ -n "$COOKIE" ] || return 0
  soap "<vim25:Logout><vim25:_this type=\"SessionManager\">$SESSIONS</vim25:_this></vim25:Logout>"
  COOKIE=
}

# Whether the console's role may remove a disk, asked as the integration's Test asks. Not the last word: the request is.
role() {
  soap "<vim25:HasPrivilegeOnEntity><vim25:_this type=\"AuthorizationManager\">$AUTHORIZATION</vim25:_this><vim25:entity type=\"Folder\">$FOLDER</vim25:entity><vim25:sessionId>$SESSION</vim25:sessionId><vim25:privId>VirtualMachine.Config.RemoveDisk</vim25:privId></vim25:HasPrivilegeOnEntity>"
  case "$FAULT$(first returnval)" in
    true) note "PASS  $STEP: the console's role has $REMOVE_DISK" ;;
    false)
      note "FAIL  $STEP: the console's role lacks $REMOVE_DISK"
      say "Nothing was changed. Add it to the console's role in ESXi's host client (the runbook says where), then run ./spike.sh detach again."
      exit 1
      ;;
    *) note "      the console's role couldn't be read (${FAULT:-no answer}): the request itself will tell" ;;
  esac
}

# The spike's VM and its disks as the host has them now. DISKS: key, controller, unit, KB, mode, parents and file, a line each.
hardware() {
  local at n disk
  must "<vim25:FindByInventoryPath><vim25:_this type=\"SearchIndex\">$SEARCH</vim25:_this><vim25:inventoryPath>ha-datacenter/vm/spike-new</vim25:inventoryPath></vim25:FindByInventoryPath>" "to look for the VM"
  MACHINE=$(first returnval)
  [ -n "$MACHINE" ] || stop "the host has no spike-new"
  properties VirtualMachine "$MACHINE" config.uuid config.changeVersion config.hardware.device runtime.powerState snapshot
  [ "$(property config.uuid)" = "$UUID" ] || stop "the host's spike-new isn't the VM this kit made, so nothing was changed"
  VERSION=$(property config.changeVersion) POWER=$(property runtime.powerState) SNAPSHOTS=$(xml "count(//$(el propSet)[$(el name)=\"snapshot\"])")
  disk="//$(el VirtualDevice)[$(el capacityInKB)]"
  n=$(xml "count($disk)")
  DISKS=
  at=1
  while [ "$at" -le "${n:-0}" ]; do
    DISKS="$DISKS$(xml "concat(($disk)[$at]/$(el key), ' ', ($disk)[$at]/$(el controllerKey), ' ', ($disk)[$at]/$(el unitNumber), ' ', ($disk)[$at]/$(el capacityInKB), ' ', ($disk)[$at]/$(el backing)/$(el diskMode), ' ', count(($disk)[$at]/$(el backing)/$(el parent)), ' ', ($disk)[$at]/$(el backing)/$(el fileName))")"$'\n'
    at=$((at + 1))
  done
  # An answer without the disks would read as a volume that is off already.
  others | grep -qE '^[^ ]+ [^ ]+ 0 ' || stop "the host didn't list the VM's system disk, so its answer can't be trusted"
}
targets() { grep -cE "$TARGET_LINE" <<< "$DISKS" || true; }
others() { grep -vE "$TARGET_LINE" <<< "$DISKS" | grep . || true; }

# The request, for the one disk whose file is exactly the volume's: read just before, and refused by the host when the VM
# changed since (changeVersion).
remove_disk() {
  local key controller unit kb mode parents file task state tries=0
  hardware
  [ "$(targets)" = 1 ] || stop "the VM has $(targets) disks with the volume's file, not one, so nothing was sent"
  read -r key controller unit kb mode parents file < <(grep -E "$TARGET_LINE" <<< "$DISKS")
  [ "$file" = "$TARGET" ] || stop "the disk picked isn't the volume's, so nothing was sent"
  [ "$unit" != 0 ] || stop "that is the system disk, so nothing was sent"
  if [ "$parents" != 0 ] || [ "$SNAPSHOTS" != 0 ]; then stop "the VM has a snapshot, so nothing was sent"; fi
  soap "$(sed -e "s|@VM@|$MACHINE|" -e "s|@VERSION@|$VERSION|" -e "s|@KEY@|$key|" -e "s|@FILE@|$file|" -e "s|@MODE@|$mode|" -e "s|@CONTROLLER@|$controller|" -e "s|@UNIT@|$unit|" -e "s|@KB@|$kb|" "$KIT/detach.xml")"
  [ -z "$FAULT" ] || stop "the host refused to take the disk off: $FAULT"
  task=$(first returnval)
  while :; do
    properties Task "$task" info
    state=$(first state)
    case $state in
      success) return 0 ;;
      error) stop "the host didn't take the disk off: $(first localizedMessage)$(permission)" ;;
    esac
    tries=$((tries + 1))
    [ "$tries" -lt 60 ] || stop "the host was still taking the disk off after two minutes"
    sleep 2
  done
}

volume_of() { sed -n "s/^$1=//p" <<< "$GOT"; }
# keeps <when>: keep is as it was, whatever happened to data.
keeps() { ask volumes; check "$1: the other volume is mounted, with its label and data" "$(volume_of keep)" "opw-keep kept-keep"; }
script() { GOT=$(over_ssh "$@" 2> "$OUT/ssh.log"); }

# An unmount that must fail, with something using the volume.
busy_first() {
  ask busy
  if script "$ROLE/opw-volume-unmount.sh" data; then note "FAIL  $STEP: a volume in use was unmounted"; else note "PASS  $STEP: a volume in use isn't unmounted"; fi
  ask volumes
  check "after that, it is still mounted" "$(volume_of data)" "opw-data kept-data"
  check "after that, fstab still has it" "$(volume_of fstab)" 1
  ask idle
}

volumes() {
  local tool
  need setup
  for tool in curl openssl xmllint; do command -v "$tool" > /dev/null || { echo "Install $tool first." >&2; exit 2; }; done
  if ! holds spike; then look; fi
  plan detach
  if [ -n "$CHANGES" ] || [ ! -s "$OUT/spike.tfstate" ]; then
    expect "create $VM
create module.spike-new.terraform_data.rebuild
create $VOLUME
create $KEEP"
    applied
  fi
  ADDRESS=$(address) || stop "Terraform has no address for the VM"
  printf '%s' "$ADDRESS" > "$OUT/address"
  rm -f "$OUT/known_hosts" "$OUT/done-detach" "$OUT/done-attach"
  answers_ssh
  ask proofs
  keeps "at the start"
  check "the volume is mounted, with its label and data" "$(volume_of data)" "opw-data kept-data"
}

detach() {
  local kept
  need volumes; load
  STAGE=detach
  UUID=$(terraform -chdir="$KIT/detach" state pull | jq -r '.resources[] | select(.module == "module.spike-new" and .type == "vsphere_virtual_machine") | .instances[0].attributes.uuid') || UUID=
  [ -n "$UUID" ] || stop "Terraform's state has no VM"
  ask boot; BEFORE=$GOT
  sign_in
  role
  hardware
  if [ "$(targets)" = 0 ]; then
    note "      the disk is off the VM already"
  else
    kept=$(others)
    ask volumes
    if [ "$(volume_of data)" = "opw-data kept-data" ]; then busy_first; fi # else an earlier try unmounted it
    script "$ROLE/opw-volume-unmount.sh" data || stop "the volume couldn't be unmounted: $(tail -n 1 "$OUT/ssh.log")"
    remove_disk
    note "PASS  $STEP: the host took the disk off, asked as the console's user"
    hardware
    check "the volume's disk is off the VM" "$(targets)" 0
    check "every other disk is as it was" "$(others)" "$kept"
  fi
  check "the VM is on" "$POWER" poweredOn
  sign_out
  ask boot
  check "the VM didn't restart" "$GOT" "$BEFORE"
  ask disks
  check "the guest sees its two other disks" "$GOT" 2
  keeps "after the detach"
  plan detach -var data_unit="$(if [ -f "$OUT/done-attach" ]; then echo 3; else echo 1; fi)"
  note "      with the volume still in the VM's file, Terraform would: ${CHANGES:-do nothing}. Not applied"
  plan detach -var attached=false
  check "with it out of the VM's file, Terraform has nothing to do, so the file is still there" "$CHANGES" ""
  [ -z "$CHANGES" ] || stop "it plans something else: $CHANGES. VM settings: ${SETTINGS:-none}. Disks: ${LABELS:-none}"
  check "Terraform names the VM's disks as before" "$LABELS" "disk0, volume-keep -> disk0, volume-keep"
}

attach() {
  need detach; load
  ask boot; BEFORE=$GOT
  plan detach -var data_unit=3
  if [ -n "$CHANGES" ]; then
    expect "update $VM"
    note "      attaching it again changes the VM's ${SETTINGS:-nothing}; disks ${LABELS:-none}"
    [ "$LABELS" = "disk0, volume-keep -> disk0, volume-keep, volume-data" ] || stop "it would change another disk, so nothing was applied"
    applied
  fi
  # On the VM again, whatever comes next: delete waits for another detach.
  rm -f "$OUT/done-detach"
  script "$ROLE/opw-volume.sh" data 3 || stop "the volume couldn't be mounted again: $(tail -n 1 "$OUT/ssh.log")"
  keeps "after the attach"
  check "the volume is back, with its label and data" "$(volume_of data)" "opw-data kept-data"
  ask boot
  check "the VM didn't restart" "$GOT" "$BEFORE"
  plan detach -var data_unit=3
  check "a second plan is empty" "$CHANGES" ""
}

delete() {
  need detach; load
  STAGE=detach
  if [ "$(volume_file)" = 1 ]; then
    plan detach -var attached=false
    expect "" # still off the VM, and its file still there
    cp "$OUT/spike.tfstate" "$OUT/before-delete.tfstate"
    plan detach-gone
    expect "delete $VOLUME"
    applied
  fi
  check "the file was deleted" "$(volume_file)" 0
  keeps "after the delete"
  plan detach-gone
  check "deleting it again has nothing to do" "$CHANGES" ""
  # As when the worker dies after the delete, before Terraform saved its state. Only planned, never applied.
  if [ -f "$OUT/before-delete.tfstate" ]; then
    plan detach-gone -state="$OUT/before-delete.tfstate"
    check "with a state that still lists the deleted file, there is nothing to do either" "$CHANGES" ""
  fi
}
