#!/bin/sh
# Whether a GitHub runner's service has a job running (SERVICE-TABS-RUNNER), for runner_read.yml and runner_restart.yml:
#   runner_job.sh <unit> <user>          the job's age in seconds and exit 0 while one runs; exit 1 when none does
#   runner_job.sh <unit> <user> restart  exit 3 while a job runs; otherwise restart the unit (one command, so the
#                                        check and the restart are as close as they can be)
# A job is a Runner.Worker process of the runner's user whose parent is the service's Runner.Listener, itself a process
# of the runner's user whose parent is the unit's main process or a child of it (runsvc.sh runs RunnerService.js, which
# runs the listener). A process a job starts, whatever it is called, descends from a Worker, so it can't pose as either
# without replacing the runner's own programs in its folder, which the runner's user (and so a job) can do: this narrows
# what a job can fake, it doesn't close it.
set -u
unit=$1
user=$2
main=$(systemctl show --property=MainPID --value -- "$unit") || exit 2
worker=""
if [ "${main:-0}" -gt 0 ] 2>/dev/null; then
  for parent in "$main" $(pgrep -P "$main"); do
    for listener in $(pgrep -u "$user" -P "$parent" -f '[b]in[^/]*/Runner[.]Listener'); do
      worker=$(pgrep -o -u "$user" -P "$listener" -f '[b]in[^/]*/Runner[.]Worker') && break 2
    done
  done
fi
if [ -n "$worker" ]; then
  [ "${3:-}" = restart ] && exit 3
  ps -o etimes= -p "$worker" | tr -d ' '
  exit 0
fi
[ "${3:-}" = restart ] && exec systemctl restart -- "$unit"
exit 1
