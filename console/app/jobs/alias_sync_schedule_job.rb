# Every day (config/recurring.yml): OPNsense's aliases read again (ACCESS-EGRESS), so one made, renamed or deleted in
# OPNsense shows on the Access card within a day. Skipped while OPNsense isn't set up.
class AliasSyncScheduleJob < ApplicationJob
  queue_as :default

  def perform
    return unless Integration.for("opnsense").set_up?

    Runs.sync_aliases!(actor: Audit::SYSTEM)
  end
end
