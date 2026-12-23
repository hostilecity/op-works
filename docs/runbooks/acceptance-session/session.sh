#!/bin/bash
# The acceptance session's checks, one per command: docs/runbooks/acceptance-session.md. It looks at the trial instance
# over SSH and says PASS or FAIL; everything that makes, changes or removes an instance is pressed in the console. It
# changes the instance only in drift, mount and backup, and each has its way back. What it finds goes in
# out/answers.txt, with no password, address or key in it. Runs with macOS's own bash 3.2.
set -euo pipefail
umask 077
export LC_ALL=C
cd "$(dirname "$0")"

KIT=$PWD
OUT=$KIT/out
ANSWERS=$OUT/answers.txt
STEP=${1:-}

say() { printf '%s\n' "$*"; }
# URLs and IP addresses are left out: the answers are pasted into issues.
hide() { sed -E -e 's#https?://[^ "]*#<address>#g' -e 's/([0-9]{1,3}\.){3}[0-9]{1,3}/<ip>/g'; }
note() { printf '%s\n' "$*" | hide | tee -a "$ANSWERS"; }
# To the error output, so it is seen when a value is being read too.
stop() { if [ -d "$OUT" ]; then note "STOP  $STEP: $*" >&2; else say "STOP  $STEP: $*" >&2; fi; exit 1; }
# check <what> <found> <expected>
check() { if [ "$2" = "$3" ]; then note "PASS  $STEP: $1"; else note "FAIL  $STEP: $1: found '${2:-nothing}', expected '$3'"; fi; }
done_() { say; say "$STEP is done. $*"; }

saved() { [ -s "$OUT/$1" ] || stop "$2"; cat "$OUT/$1"; }
host_name() { case $1 in '' | -* | *[!A-Za-z0-9.@:_-]*) stop "'$1' isn't an address" ;; esac; }

# on <address> <command> [arguments]: guest.sh on the instance, as root. The instance's host keys are this session's own,
# as a rebuild changes them; the jump host's is yours, as always.
on() {
  local address=$1
  shift
  ssh -o BatchMode=yes -o ConnectTimeout=10 -o LogLevel=ERROR -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="\"$OUT/known_hosts\"" \
    -J "$JUMP" "engineer@$address" sudo -n sh -s -- "$@" < "$KIT/guest.sh"
}
# Why something failed is for the screen alone: ssh names hosts and folders.
ask() {
  if GOT=$(on "$@" 2> "$OUT/ssh.log"); then return 0; fi
  tail -n 3 "$OUT/ssh.log" >&2
  stop "$2 didn't work: the reason is above, on the screen only"
}
# change <command>: one that changes the instance, which refuses it unless it is this session's trial.
change() { ask "$ADDRESS" "$1" "$(saved name 'run setup first')" "$(saved mark 'run setup first')"; }
# A fact by name, from the last reading or, with a file, from an earlier one.
fact() { sed -n "s/^$1=//p" "${2:-$OUT/now}"; }
look() { ask "$ADDRESS" facts; printf '%s\n' "$GOT" > "$OUT/now"; }
kept() { check "the row written at the start is there" "$(fact kept)" "$(saved mark 'run setup first')"; }
same_volume() { check "volume data is the same filesystem, never formatted again" "$(fact data_uuid)" "$(fact data_uuid "$OUT/first")"; }
placed() {
  check "volume data is mounted at /srv/data" "$(fact data_mounted)" yes
  check "Docker keeps its data on it" "$(fact docker_root) $(fact docker_driver)" "/srv/data/docker overlay2"
  check "PostgreSQL keeps its data on it" "$(fact postgres_data)" /srv/data/postgresql/17
  check "PostgreSQL is running" "$(fact postgres)" running
}
# tries <from> <to> <port>: whether one instance reaches another: yes, no, or no answer when ssh itself failed.
tries() {
  local status=0
  ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="\"$OUT/known_hosts\"" \
    -J "$JUMP" "engineer@$1" "timeout 5 bash -c '</dev/tcp/$2/$3'" > /dev/null 2>&1 || status=$?
  case $status in 0) echo yes ;; 255) echo "no answer over SSH" ;; *) echo no ;; esac
}
# relabel <address> <label>...: whole addresses by their labels, never one inside another. Twice, for two side by side.
relabel() {
  local script='' address
  while [ $# -gt 1 ]; do
    address=$(printf '%s' "$1" | sed 's/[.]/[.]/g')
    script="$script;s#(^|[^0-9A-Za-z.-])$address([^0-9A-Za-z.-]|\$)#\\1$2\\2#g"
    script="$script;s#(^|[^0-9A-Za-z.-])$address([^0-9A-Za-z.-]|\$)#\\1$2\\2#g"
    shift 2
  done
  sed -E "${script#;}"
}
# Waits until the instance answers, on another boot than $1.
another_boot() {
  local tries=0 boot
  say "Waiting for the instance to come back..."
  until boot=$(on "$ADDRESS" boot 2> /dev/null) && [ -n "$boot" ] && [ "$boot" != "$1" ]; do
    tries=$((tries + 1))
    [ "$tries" -lt 40 ] || stop "it didn't come back within ten minutes: look at its console in ESXi's host client"
    sleep 5
  done
}

case $STEP in
  setup)
    host_name "${2:-}"
    case ${3:-} in '' | [!a-z]* | *[!a-z0-9-]*) stop "say the trial's name too: ./session.sh setup <the console's server> trial-1" ;; esac
    mkdir -p "$OUT"
    if [ "$(cat "$OUT/name" 2> /dev/null)" != "$3" ] || [ ! -s "$OUT/mark" ]; then
      rm -f "$OUT/address" "$OUT/first" "$OUT/known_hosts"
      printf 'kept-%s\n' "$(openssl rand -hex 4)" > "$OUT/mark"
    fi
    printf '%s\n' "$3" > "$OUT/name"
    printf '%s\n' "$2" > "$OUT/jump"
    ssh -o BatchMode=yes -o ConnectTimeout=10 "$2" true || stop "the console's server didn't answer: is the VPN on, and the SSH key loaded?"
    say "Ready."
    exit 0
    ;;
  answers) [ -s "$ANSWERS" ] || stop "nothing recorded yet"; cat "$ANSWERS"; exit 0 ;;
  clean)
    rm -f "$OUT/secret" "$OUT/known_hosts" "$OUT/address"
    say "The trial password is gone from this Mac. The answers stay in out/answers.txt."
    exit 0
    ;;
  secret | git | page | start | drift | isolation | grown | mount | backup | rebuilt | attached) ;;
  *) say "Commands: setup secret start git page drift isolation grown mount backup rebuilt attached answers clean"; exit 2 ;;
esac
JUMP=$(saved jump "run setup first")
ADDRESS=
case $STEP in
  drift | isolation | grown | mount | backup | rebuilt) ADDRESS=$(saved address "run start first") ;;
esac

case $STEP in
  # A password only this session uses. It goes on the clipboard, never on the screen, and git and page look for it.
  secret)
    [ -s "$OUT/secret" ] || openssl rand -hex 20 > "$OUT/secret"
    tr -d '\n' < "$OUT/secret" | pbcopy
    done_ "The trial password is on the clipboard. Paste it as the value of TRIAL_DB_PASSWORD, and nowhere else."
    ;;
  start)
    rm -f "$OUT/address" # an earlier one may be another instance's by now
    host_name "${2:-}"
    ADDRESS=$2
    change mark
    printf '%s\n' "$ADDRESS" > "$OUT/address"
    look
    cp "$OUT/now" "$OUT/first"
    note "Session started $(date -u '+%Y-%m-%d %H:%M UTC')"
    placed
    check "the app's user is there" "$(fact user)" trial
    check "its four databases are there, and are its own" "$(fact databases)" "trial_app trial_app_cable trial_app_cache trial_app_queue"
    kept
    done_ "Next: ./session.sh git"
    ;;
  # The password in anything pushed: main, and the branches of the console's changes. git reads it from the file.
  git)
    saved secret "run secret first" > /dev/null
    cd "$KIT/../../.." # git looks only under the folder it is run in
    git fetch --quiet origin || stop "git fetch failed"
    refs=$(git for-each-ref --format='%(refname)' refs/remotes/origin/main 'refs/remotes/origin/console/change-*')
    [ -n "$refs" ] || stop "no branch to look in"
    named=$(git grep -l -F TRIAL_DB_PASSWORD origin/main -- '*.services.yml' | grep -c . || true)
    check "main names the secret" "$([ "$named" -gt 0 ] && echo yes || echo no)" yes
    found=0
    # shellcheck disable=SC2086 # refs, one word each
    git grep -q -F -f "$OUT/secret" $refs -- || found=$?
    [ "$found" -le 1 ] || stop "git grep failed"
    check "its value is in no pushed file" "$([ "$found" = 1 ] && echo absent || echo FOUND)" absent
    done_ "Next: copy each page the runbook names, and ./session.sh page <its name>"
    ;;
  page)
    # What only that page says, so an earlier copy doesn't pass for it.
    case ${2:-} in
      change) words='Changed files' open="open Technical details" ;;
      run-log) words='PLAY RECAP' open="open Install its services" ;;
      secrets) words='Named by' open="open Settings, Service secrets" ;;
      *) stop "say which page: change, run-log or secrets" ;;
    esac
    about=TRIAL_DB_PASSWORD
    [ "$2" = secrets ] || about=$(saved name "run setup first")
    saved secret "run secret first" > /dev/null
    pbpaste > "$OUT/page"
    lines=$(grep -c . "$OUT/page" || true)
    found=absent right=yes
    if grep -q -F -f "$OUT/secret" "$OUT/page"; then found=FOUND; fi
    grep -q -i -F "$words" "$OUT/page" && grep -q -F "$about" "$OUT/page" || right=no
    rm -f "$OUT/page"
    # A password found is said whatever the page is.
    [ "$right" = yes ] || [ "$found" = FOUND ] || stop "the clipboard doesn't hold that page: $open, click on the page, select all, copy, then run this again"
    check "the password isn't on the page $2 ($lines lines looked at)" "$found" absent
    ;;
  drift)
    case ${2:-} in
      on)
        change drift-on
        look
        check "the container is gone" "$(fact postgres)" none
        done_ "Press Check now in the console: it must say Drifted."
        ;;
      look)
        look
        check "Check now changed nothing: the container is still gone" "$(fact postgres)" none
        done_ "Next: ./session.sh drift off"
        ;;
      off)
        change drift-off
        look
        check "PostgreSQL is running again" "$(fact postgres)" running
        kept
        done_ "Press Check now again: it must say In sync."
        ;;
      *) stop "say on, look or off" ;;
    esac
    ;;
  # Two instances of one tenant reach each other; one of another tenant reaches only what a rule allows.
  isolation)
    neighbour=${2:-} other=${3:-}
    host_name "$neighbour"
    host_name "$other"
    result=0
    JUMP=$JUMP KNOWN_HOSTS=$OUT/known_hosts "$KIT/../../../tf-config/test-tenants/check.sh" "$ADDRESS" "$neighbour" "$other" > "$OUT/isolation" 2>&1 || result=$?
    relabel "$ADDRESS" trial "$neighbour" neighbour "$other" outsider a1 trial m1 neighbour b1 outsider < "$OUT/isolation" | hide | tee -a "$ANSWERS"
    check "every line above is a PASS" "$result" 0
    check "outsider doesn't reach neighbour on 22" "$(tries "$other" "$neighbour" 22)" no
    check "outsider reaches neighbour on 443, which a rule allows" "$(tries "$other" "$neighbour" 443)" yes
    done_
    ;;
  grown)
    case ${2:-} in '' | *[!0-9]*) stop "give the new size in GB: ./session.sh grown 14" ;; esac
    look
    size=$(fact data_gb)
    before=$(fact data_gb "$OUT/first")
    # ext4 keeps a few percent for itself.
    check "volume data's filesystem grew to about $2 GB (it was $before, it is $size)" \
      "$(awk -v now="$size" -v was="$before" -v want="$2" 'BEGIN { print (was > 0 && now > was && now > want * 0.93 && now <= want) ? "yes" : "no" }')" yes
    check "the instance was off and on again" "$([ "$(fact boot)" != "$(fact boot "$OUT/first")" ] && echo yes || echo no)" yes
    same_volume
    placed
    kept
    done_
    ;;
  mount)
    case ${2:-} in
      off)
        ask "$ADDRESS" boot
        boot=$GOT
        say "Restarting it with its volume missing. Docker waits up to a minute and a half for it."
        change mount-off
        another_boot "$boot"
        tries=0
        while :; do
          ask "$ADDRESS" mount-look
          printf '%s\n' "$GOT" > "$OUT/now"
          [ "$(fact jobs)" != 0 ] || break
          tries=$((tries + 1))
          [ "$tries" -lt 40 ] || break
          sleep 5
        done
        check "the volume isn't mounted" "$(fact data_mounted)" no
        check "Docker didn't start without it" "$([ "$(fact docker)" = active ] && echo started || echo waited)" waited
        check "nothing was written where the volume belongs" "$(fact under)" 0
        done_ "Now: ./session.sh mount on"
        ;;
      on)
        change mount-on
        look
        placed
        same_volume
        kept
        done_
        ;;
      *) stop "say off or on" ;;
    esac
    ;;
  backup)
    case ${2:-} in
      off) change backup-off; done_ "The next backup fails. Press Rebuild in the console." ;;
      on) change backup-on; done_ "Backups work again." ;;
      *) stop "say off or on" ;;
    esac
    ;;
  rebuilt)
    # The new server has new host keys. Only this session's own file forgets the old ones.
    rm -f "$OUT/known_hosts"
    look
    check "it is a new server, at the same address" "$([ "$(fact machine)" != "$(fact machine "$OUT/first")" ] && echo new || echo old)" new
    check "it kept its name" "$(fact hostname)" "$(fact hostname "$OUT/first")"
    same_volume
    placed
    check "its databases are there" "$(fact databases)" "$(fact databases "$OUT/first")"
    kept
    done_
    ;;
  attached)
    rm -f "$OUT/address" # the first trial is gone, and its address is free for another instance
    host_name "${2:-}"
    ADDRESS=$2
    rm -f "$OUT/known_hosts"
    look
    check "it is another instance" "$([ "$(fact hostname)" != "$(fact hostname "$OUT/first")" ] && echo yes || echo no)" yes
    same_volume
    check "the new volume extra is mounted at /srv/extra" "$(fact extra_mounted)" yes
    placed
    check "the databases came with the volume" "$(fact databases)" "$(fact databases "$OUT/first")"
    kept
    done_
    ;;
esac
