# What a run is called on Activity, its own page and the bell (ACTIVITY-CHANGES; the spec's table): plainly, as what it did
# (Checked), is doing (Checking) or couldn't do. Run#title stays what the audit log and the log lines call it.
class RunTitle
  # Each job type: its name in the Type filter, and what it does. %{on}: its instance; %{root}: what it checked, %{tenant}:
  # its tenant; %{change}: the change it is for.
  TYPES = {
    "plan" => [ "Drift check", "Check for drift in %{root}" ], "service_check" => [ "Service check", "Check services on %{on}" ], "backup_check" => [ "Backup check", "Check backups on %{on}" ],
    "restore_test" => [ "Restore test", "Restore a test copy of %{on}'s backup" ], "backup_now" => [ "Backup", "Back up %{on}" ], "restore" => [ "Restore", "Restore a database on %{on}" ],
    "postgres_maintenance" => [ "PostgreSQL maintenance", "Maintain PostgreSQL on %{on}" ], "postgres_upgrade" => [ "PostgreSQL update", "Update PostgreSQL on %{on}" ],
    "size_check" => [ "Disk sizes", "Measure disks on %{on}" ], "alias_sync" => [ "Firewall aliases", "Read the firewall's aliases" ], "repository_read" => [ "Repositories", "Read GitHub's repositories" ], "integration_check" => [ "Connection test", "Test the %{integration}connection" ],
    "image_build" => [ "Image build", "Build an image, %{image}" ], "pull_reconcile" => [ "Clean-up of closed changes", "Clean up closed changes" ], "runner_restart" => [ "Runner restart", "Restart the runner on %{on}" ],
    "services_restart" => [ "Container restart", "Restart containers on %{on}" ], "volumes" => [ "Volume setup", "Set up volumes on %{on}" ], "system_disk" => [ "System disk", "Grow %{on}'s filesystem" ], "old_copy" => [ "Old copy removal", "Remove an old copy of %{on}'s data" ], "runner_read" => [ "Runner read", "Read the runner on %{on}" ],
    "tunnel_read" => [ "Tunnel read", "Read the tunnel on %{on}" ], "postgres_read" => [ "PostgreSQL read", "Read PostgreSQL on %{on}" ],
    "tenant_assign" => [ "Interface assignment", "Assign %{tenant}'s interface" ], "tenant_unassign" => [ "Interface removal", "Unassign %{tenant}'s interface" ],
    "propose" => [ "Change check", "Check %{change}" ], "service_propose" => [ "Services change check", "Check %{change}" ], "apply" => [ "Change", "Carry out %{change}" ], "service_apply" => [ "Services change", "Carry out %{change}" ],
    "service_install" => [ "Services install", "Install services for %{change}" ], "fleet_retire" => [ "Host retirement", "Retire a host in Fleet Security for %{change}" ],
    "reboot" => [ "Reboot", "Reboot %{on}" ], "power" => [ "Stop or start", "Stop %{on}" ], "maintenance" => [ "Maintenance", "Turn %{turn} maintenance for %{app}" ], "docker_read" => [ "Docker read", "Read Docker on %{on}" ],
    "docker_prune" => [ "Image clean-up", "Remove unused images on %{on}" ], "container_logs" => [ "Container logs", "Show %{container}'s logs on %{on}" ], "ssh_keys" => [ "SSH keys", "Update the SSH keys on %{tenant}'s instances" ], "ssh_keys_read" => [ "SSH keys read", "Read the SSH keys on %{tenant}'s instances" ], "console_key" => [ "Console's SSH key", "Sign in with the console's new SSH key" ], "pull_close" => [ "Close a change", "Close the pull request of %{change}" ], "abandon" => [ "Abandoned move", "Abandon %{change}" ]
  }.freeze
  # Those the system starts only on a schedule. Another of its runs may follow something else, which no run records.
  SCHEDULED = %w[restore_test size_check alias_sync image_build pull_reconcile runner_read tunnel_read docker_read ssh_keys_read].freeze

  attr_reader :run, :change

  # change: the one the run is part of (Run.parts), when that is known; failure: what it said when it failed.
  def initialize(run, change: run.part_of, failure: (run.failure_said if run.failed?))
    @run = run
    @change = change
    @failure = failure
  end

  # The runs' titles, with one query for each thing they are read with, however many.
  def self.for(runs)
    parts = Run.parts(runs)
    said = RunLogLine.failures(runs.select(&:failed?).map(&:id))
    runs.map { new(_1, change: parts[_1.id], failure: said[_1.id]) }
  end

  def self.types = TYPES.map { |type, (name, _)| [ name, type ] }

  def to_s
    case run.state
    when "succeeded" then Wording.done(base)
    when "failed" then rebooted_or_looked? || unsure? ? base : "Couldn't #{base.downcase_first}"
    when "running" then Wording.doing(base)
    else base
    end
  end

  # One line of what came of it: why it failed, what change it is part of, or its result's first sentence.
  def note
    return failure if run.failed?
    return "Part of #{ChangeTitle.new(change).now}" if change

    run.summary.to_s.lines.first.to_s.strip.split(/(?<=\.) /).first.to_s.delete_suffix(".").presence
  end

  def failure = run.why&.sentence || @failure || run.failure_text

  # What the run said itself about its failure, in its log.
  def said = @failure

  # "Schedule", "Automatic", or who started it.
  def starter
    return run.started_by_label unless run.started_by_type == "system"

    SCHEDULED.include?(run.job_type) ? "Schedule" : "Automatic"
  end

  private

  # A reboot, stop or start that was asked for, or a look at one (INSTANCE-REBOOT, INSTANCE-POWER): its failure says how it ended, not that it wasn't.
  def rebooted_or_looked? = { "reboot" => Reboot, "power" => Power }[run.job_type]&.new(run)&.asked? || false

  # A switch of maintenance that ended without knowing (INSTANCE-MAINTENANCE): it may have worked.
  def unsure? = run.job_type == "maintenance" && MaintenanceSwitch.new(run).unknown?

  # A type from before, kept for its rows, has no words of its own.
  def base
    return "Check whether #{on} is #{run.parameters.fetch('turn', 'back')}" if run.parameters["look_only"]
    return "Change what visitors to #{run.parameters['app']} get" if run.job_type == "maintenance" && MaintenanceSwitch.new(run).change?
    return "Start #{on}" if run.job_type == "power" && run.parameters["turn"] == "on"
    return "Restart #{run.parameters['container']} on #{on}" if run.job_type == "services_restart" && run.parameters["container"]

    _, words = TYPES[run.job_type]
    return "#{run.job_type.humanize}#{" on #{on}" if on}" unless words

    format(words, on:, root:, tenant: Tenants::Roots.name_of(run.root), image:, integration:, change: "change ##{run.parameters['change_request']}", turn: run.parameters["turn"], app: run.parameters["app"], container: run.parameters["container"])
  end

  def on = run.parameters["instance"]

  def root = { Tenants::Roots::NETWORK => "the network", Tenants::Roots::HOST => "the host" }.fetch(run.root) { Tenants::Roots.label(run.root) }

  def image = ImageFamilies.all[run.parameters["image"]]&.label || run.parameters["image"]

  def integration = Integrations::Catalog::BY_KEY[run.parameters["integration"]]&.then { "#{_1.label} " }
end
