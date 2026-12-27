#!/bin/sh
# The inventory made of main's own instance files, and every playbook's syntax with it (Infra CI). Run in ansible/, last: it
# leaves a file that the inventory refuses. This checkout is thrown away.
set -eu
./inventory.py > /dev/null
for playbook in *.yml; do
  [ "$playbook" = requirements.yml ] || set -- "$@" "$playbook"
done
ansible-playbook --syntax-check "$@"
# A services file edited by hand fails the run, not a run against no hosts (R116-4).
# A VM of the step's own, in a tenant root it makes: main may have no VMs at all once every one is retired.
python tests/edited_services_fixture.py ../tf-config/tenants/ci-edited
if ansible-playbook --syntax-check playbook.yml; then echo "an edited services file was accepted"; exit 1; fi
