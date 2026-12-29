module Audit
  # Every audit action, with the words the audit log shows for it (FR-S.4). Later features add theirs here: approvals
  # (P1-RUNS), integration changes (P1-INTEGRATIONS), settings.
  module Actions
    OPERATOR_SIGNED_IN = "operator.signed_in"
    OPERATOR_ALLOWED = "operator.allowed"
    OPERATOR_DISALLOWED = "operator.disallowed"
    SECOND_FACTOR_ENROLLED = "second_factor.enrolled"
    SECOND_FACTOR_REPLACED = "second_factor.replaced"
    SECOND_FACTOR_RECOVERY_CODES_REPLACED = "second_factor.recovery_codes_replaced"
    SECOND_FACTOR_STEP_UP_PASSED = "second_factor.step_up_passed"
    SECOND_FACTOR_STEP_UP_FAILED = "second_factor.step_up_failed"
    # An action that needed no new code, since the session had given one in the last 8 hours (CODE-DIALOG).
    SECOND_FACTOR_RELIED_ON = "second_factor.relied_on"
    SECOND_FACTOR_RECOVERY_CODE_USED = "second_factor.recovery_code_used"
    SECOND_FACTOR_LOCKED = "second_factor.locked"
    SECOND_FACTOR_RESET = "second_factor.reset"
    RUN_STARTED = "run.started"
    RUN_FINISHED = "run.finished"
    INTEGRATION_CHANGED = "integration.changed"
    DEPLOY_PAUSED = "deploy.paused"
    DEPLOY_REFUSED = "deploy.refused"
    DEPLOY_RESUMED = "deploy.resumed"
    INSTANCE_PROTECTED = "instance.protected"
    INSTANCE_UNPROTECTED = "instance.unprotected"
    # UBI-REQUEST: what an instance runs, where the console didn't know.
    INSTANCE_SYSTEM_CHOSEN = "instance.system_chosen"
    # INSTANCE-REBOOT: who asked for it, beside its run's own entries.
    INSTANCE_REBOOT_REQUESTED = "instance.reboot_requested"
    # INSTANCE-POWER: the same.
    INSTANCE_STOP_REQUESTED = "instance.stop_requested"
    INSTANCE_START_REQUESTED = "instance.start_requested"
    # INSTANCE-MAINTENANCE: on or off for visitors, once it is so, and by whom; and ended without anyone asking.
    MAINTENANCE_TURNED_ON = "maintenance.turned_on"
    MAINTENANCE_TURNED_OFF = "maintenance.turned_off"
    MAINTENANCE_CHANGED = "maintenance.changed"
    MAINTENANCE_ENDED = "maintenance.ended"
    # SERVICE-TABS-DOCKER: who was shown a container's logs, and how many lines. Never a line.
    CONTAINER_LOGS_SHOWN = "container.logs_shown"
    CHANGE_PROPOSED = "change_request.proposed"
    CHANGE_APPROVED = "change_request.approved"
    # Main had moved since the approval, and its new plan was the approved one (FR-S.2; owner, 2026-12-26).
    CHANGE_SAME_PLAN = "change_request.same_plan"
    CHANGE_REJECTED = "change_request.rejected"
    CHANGE_SUPERSEDED = "change_request.superseded"
    CHANGE_DISMISSED = "change_request.dismissed"
    # An operator said the instance a Grow's worker powered off and didn't power on again is as they want it
    # (VOLUME-DISKS part 3).
    CHANGE_POWER_CHECKED = "change_request.power_checked"
    # An access change took another operation while it waited for approval (ACCESS-V3): a new commit on its branch.
    CHANGE_JOINED = "change_request.joined"
    # SSH-KEYS: a tenant's deploy key. Its public half's fingerprint; the console never has the other half.
    DEPLOY_KEY_MADE = "tenant.deploy_key_made"
    DEPLOY_KEY_REPLACED = "tenant.deploy_key_replaced"
    DEPLOY_KEY_PUT = "tenant.deploy_key_put"
    DEPLOY_KEY_NOT_NEEDED = "tenant.deploy_key_not_needed"
    SSH_KEY_KNOWN = "ssh_key.known"
    SSH_KEY_REMOVED = "ssh_key.removed"
    SSH_KEYS_TAKEN = "ssh_keys.taken"
    SSH_KEYS_ADDABLE = "ssh_keys.addable"
    SSH_KEYS_CONSOLE = "ssh_keys.console"
    CONSOLE_KEY_SWITCHED = "console_key.switched"
    CONSOLE_KEY_WITHOUT = "console_key.finished_without"
    CONSOLE_KEY_STOPPED = "console_key.stopped"
    CONSOLE_KEY_ENDED = "console_key.ended"
    INSTANCE_KEY_KEPT = "instance.deploy_key_kept"
    INSTANCE_KEY_REMOVED = "instance.deploy_key_removed"
    TENANT_DELETING = "tenant.deleting"
    RAIL_DROPPING = "tenant.rail_dropping"
    RAIL_DROPPED = "tenant.rail_dropped"
    TENANT_DELETED = "tenant.deleted"
    # TENANT-RENAME's migration (ADR 0023 point 7): the one event recording the projects' new keys, and its reversal.
    TENANTS_RENAMED = "tenants.renamed"
    TENANTS_RENAME_REVERTED = "tenants.rename_reverted"
    INSTANCE_TYPE_ADDED = "instance_type.added"
    INSTANCE_TYPE_CHANGED = "instance_type.changed"
    INSTANCE_TYPE_REMOVED = "instance_type.removed"
    HOST_CAPACITY_CHANGED = "host_capacity.changed"
    IMAGE_PROMOTED = "image.promoted"
    IMAGE_RETIRED = "image.retired"
    SERVICE_SECRET_SET = "service_secret.set"
    SERVICE_SECRET_REMOVED = "service_secret.removed"
    # TENANT-MOVE (ADR 0023 point 5): a move resumed from its first step not done, and a half-done import abandoned
    # (terraform state rm of exactly its addresses, ADR 0001's one exception).
    MOVE_RESUMED = "move.resumed"
    MOVE_ABANDONED = "move.abandoned"
    # An instance's records have its new name, and a rename's last steps run again (INSTANCE-RENAME).
    INSTANCE_RENAMED = "instance.renamed"
    RENAME_RETRIED = "rename.retried"
    # CONSOLE-MOVE-RUNBOOK: the console's own VM, moved by hand, and its records moved to its new tenant (ConsoleMove).
    MOVE_RECORDED_BY_HAND = "move.recorded_by_hand"
    # ACCESS-PORTS (ADR 0001's exception): a VM's exposed port, saved at once in the console's database, changing no rule.
    EXPOSURE_ADDED = "exposure.added"
    EXPOSURE_REMOVED = "exposure.removed"
    # CLOUDFLARE-ACCESS-SERVICE (ADR 0025): an allow list's addresses saved, before and after.
    ACCESS_LIST_SAVED = "access_list.saved"

    LABELS = {
      OPERATOR_SIGNED_IN => "Signed in",
      OPERATOR_ALLOWED => "Operator allowed",
      OPERATOR_DISALLOWED => "Operator removed",
      SECOND_FACTOR_ENROLLED => "Second factor set up",
      SECOND_FACTOR_REPLACED => "Moved to a new phone",
      SECOND_FACTOR_RECOVERY_CODES_REPLACED => "Recovery codes replaced",
      SECOND_FACTOR_STEP_UP_PASSED => "Step-up passed",
      SECOND_FACTOR_STEP_UP_FAILED => "Step-up refused",
      SECOND_FACTOR_RELIED_ON => "Earlier code relied on",
      SECOND_FACTOR_RECOVERY_CODE_USED => "Recovery code used",
      SECOND_FACTOR_LOCKED => "Approvals locked",
      SECOND_FACTOR_RESET => "Second factor reset",
      RUN_STARTED => "Run started",
      RUN_FINISHED => "Run finished",
      INTEGRATION_CHANGED => "Integration changed",
      DEPLOY_PAUSED => "Runs paused for a deploy",
      DEPLOY_REFUSED => "Deploy refused: a run was applying",
      DEPLOY_RESUMED => "Runs resumed after a deploy",
      INSTANCE_PROTECTED => "Instance protected",
      INSTANCE_UNPROTECTED => "Instance no longer protected",
      INSTANCE_SYSTEM_CHOSEN => "Operating system chosen",
      INSTANCE_REBOOT_REQUESTED => "Reboot requested",
      INSTANCE_STOP_REQUESTED => "Stop requested",
      INSTANCE_START_REQUESTED => "Start requested",
      MAINTENANCE_TURNED_ON => "Maintenance turned on",
      MAINTENANCE_TURNED_OFF => "Maintenance turned off",
      MAINTENANCE_CHANGED => "Maintenance changed",
      MAINTENANCE_ENDED => "Maintenance ended",
      CONTAINER_LOGS_SHOWN => "Container logs shown",
      CHANGE_PROPOSED => "Change proposed",
      CHANGE_APPROVED => "Change approved",
      CHANGE_SAME_PLAN => "Main had moved, same plan as approved",
      CHANGE_REJECTED => "Change rejected",
      CHANGE_SUPERSEDED => "Change superseded",
      CHANGE_DISMISSED => "Change dismissed",
      CHANGE_POWER_CHECKED => "Instance's power confirmed after a grow",
      CHANGE_JOINED => "Change extended",
      DEPLOY_KEY_MADE => "Deploy key made",
      DEPLOY_KEY_REPLACED => "Deploy key replaced",
      DEPLOY_KEY_PUT => "Deploy key added to instances",
      DEPLOY_KEY_NOT_NEEDED => "Deploy key not needed",
      SSH_KEY_KNOWN => "SSH key kept",
      SSH_KEY_REMOVED => "SSH key removal requested",
      SSH_KEYS_TAKEN => "SSH keys taken from main",
      SSH_KEYS_ADDABLE => "SSH keys can be added",
      SSH_KEYS_CONSOLE => "Console's SSH key seen on main",
      CONSOLE_KEY_SWITCHED => "Console's SSH key switched to the new one",
      CONSOLE_KEY_WITHOUT => "Console's SSH key rotated without an instance",
      CONSOLE_KEY_STOPPED => "Console's SSH key rotation stopped",
      CONSOLE_KEY_ENDED => "Console's SSH key rotation ended",
      INSTANCE_KEY_KEPT => "Deploy key kept",
      INSTANCE_KEY_REMOVED => "Deploy key removal requested",
      TENANT_DELETING => "Tenant deletion started",
      RAIL_DROPPING => "Rail drop started",
      RAIL_DROPPED => "Rail dropped",
      TENANT_DELETED => "Tenant deleted",
      TENANTS_RENAMED => "Projects became tenants",
      TENANTS_RENAME_REVERTED => "Tenants became projects again",
      INSTANCE_TYPE_ADDED => "Size added",
      INSTANCE_TYPE_CHANGED => "Size changed",
      INSTANCE_TYPE_REMOVED => "Size removed",
      HOST_CAPACITY_CHANGED => "Host capacity changed",
      IMAGE_PROMOTED => "Image promoted",
      IMAGE_RETIRED => "Image retired",
      SERVICE_SECRET_SET => "Service secret set",
      SERVICE_SECRET_REMOVED => "Service secret removed",
      MOVE_RESUMED => "Move resumed",
      MOVE_ABANDONED => "Move's import abandoned",
      INSTANCE_RENAMED => "Instance renamed",
      RENAME_RETRIED => "Rename tried again",
      MOVE_RECORDED_BY_HAND => "Move by hand recorded",
      EXPOSURE_ADDED => "Port exposed",
      EXPOSURE_REMOVED => "Port no longer exposed",
      ACCESS_LIST_SAVED => "Allow list saved"
    }.freeze

    ALL = LABELS.keys.freeze

    def self.label(action) = LABELS.fetch(action, action)
  end
end
