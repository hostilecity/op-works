#!/bin/sh
# After each job (ACTIONS_RUNNER_HOOK_JOB_COMPLETED, as the runner's user), and with "daily" from
# op-works-runner-cleanup.timer (as root): run the clean-ups the role installed for this instance. Today that is only
# Docker's (runner-docker-cleanup.sh), installed only when the instance's services include docker
# (RUNNER-DOCKER-OPTIONAL, #296). A runner without Docker keeps this hook, so its .env never changes when docker is added
# or removed, and it then does nothing: GitHub's runner cleans its own work folder.
#
# The lock is opened read-only, so the runner's user can take it too: a job holding it only stops clean-ups (a denial
# of service, nothing more).
exec 9< /usr/local/lib/op-works/runner-cleanup.lock
flock -n 9 || exit 0
# The hook runs inside the finishing job; the timer must not remove a running job's containers.
if [ "${1:-}" = daily ] && pgrep -f 'bin/Runner.Worker' > /dev/null; then exit 0; fi
if [ -x /usr/local/lib/op-works/runner-docker-cleanup.sh ]; then
  /usr/local/lib/op-works/runner-docker-cleanup.sh
fi
exit 0
