#!/bin/sh
# Whether a GitHub runner's service has a job running (SERVICE-TABS-RUNNER, RUNNER-REGISTRATION-SCOPE), for the role,
# runner_read.yml and runner_restart.yml:
#   runner_job.sh <unit> <user>                     the job's age in seconds and exit 0 while one runs; exit 1 when none does
#   runner_job.sh <unit> <user> restart|stop        exit 3 while a job runs; otherwise restart or stop the unit (one
#                                                   command, so the check and the action are as close as they can be)
#   runner_job.sh --each <user> <since> <unit>...   restart each unit that hasn't started since <since> (unix seconds)
#                                                   and runs no job; exit 3 while any still runs one (naming them), else 0
# A job is a Runner.Worker process of the runners' user whose parent is the service's Runner.Listener, itself a process
# of that user whose parent is the unit's main process or a child of it (runsvc.sh runs RunnerService.js, which runs the
# listener). A process a job starts, whatever it is called, descends from a Worker, so it can't pose as either without
# replacing the runner's own programs in its folder, which the runners' user (and so a job) can do: this narrows what a
# job can fake, it doesn't close it. Exit 2 when systemd can't be asked.
set -u

# The pid of the unit's job's Runner.Worker, printed; status 1 when it runs none, 2 when systemd can't be asked.
worker() {
  main=$(systemctl show --property=MainPID --value -- "$1") || return 2
  if [ "${main:-0}" -gt 0 ] 2>/dev/null; then
    for parent in "$main" $(pgrep -P "$main"); do
      for listener in $(pgrep -u "$2" -P "$parent" -f '[b]in[^/]*/Runner[.]Listener'); do
        pgrep -o -u "$2" -P "$listener" -f '[b]in[^/]*/Runner[.]Worker' && return 0
      done
    done
  fi
  return 1
}

if [ "${1:-}" = --each ]; then
  user=$2
  since=$3
  shift 3
  busy=""
  for unit in "$@"; do
    started=$(systemctl show --timestamp=unix --property=ActiveEnterTimestamp --value -- "$unit") || exit 2
    started=${started#@}
    if [ "${started:-0}" -ge "$since" ] 2>/dev/null; then continue; fi
    found=$(worker "$unit" "$user")
    status=$?
    [ "$status" -eq 2 ] && exit 2
    if [ "$status" -eq 0 ] && [ -n "$found" ]; then
      busy="$busy $unit"
      continue
    fi
    systemctl restart -- "$unit" || exit 2
  done
  if [ -n "$busy" ]; then
    echo "busy:$busy"
    exit 3
  fi
  exit 0
fi

unit=$1
user=$2
found=$(worker "$unit" "$user")
status=$?
[ "$status" -eq 2 ] && exit 2
if [ "$status" -eq 0 ] && [ -n "$found" ]; then
  case "${3:-}" in restart | stop) exit 3 ;; esac
  ps -o etimes= -p "$found" | tr -d ' '
  exit 0
fi
case "${3:-}" in
  restart) exec systemctl restart -- "$unit" ;;
  stop) exec systemctl stop -- "$unit" ;;
esac
exit 1
