module Runs
  # Turns maintenance on or off for one instance, on one tunnel (INSTANCE-MAINTENANCE, FR-6.8; ADR 0001's exception, ADR
  # 0003): ansible/maintenance.yml from main, limited to the tunnel's instance. It changes one name in that instance's own
  # record, and nothing of main that isn't applied there yet. Runs on one tunnel, a services change and a reboot of its
  # instance wait for each other on its Ansible key, and each reads the record when it starts, so two presses both hold.
  #
  # Before the play begins, that is saved (MaintenanceSwitch): a run cut off after it is never taken for one that changed
  # nothing, nor for one that did. The play's own report says how it ended, and tunnel_read says what is so after that.
  #
  # What visitors get is the switch's own from the press (MAINTENANCE-JSON), and no parameter: the JSON goes to the play in
  # base64, so nothing there reads it as a template.
  class MaintenanceJob < RunJob
    include AnsibleWork
    include OriginWork

    job_type "maintenance"
    NEEDED = %w[github_app vm_access].freeze
    READS_REPORTS = true
    parameter :tenant, :tenant
    parameter :instance, :name
    parameter :app, :name
    parameter :turn, :choice, in: %w[on off]
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{MaintenanceSwitch.new(Run.find(run_id)).tunnel}" }, duration: 1.hour

    ANSIBLE_TIMEOUT = 15.minutes
    RENAME_POLL = 15.seconds
    MARKER = "OP_WORKS_MAINTENANCE ".freeze
    REASONS = { MaintenanceSwitch::TUNNEL_DOWN => "tunnel_down", MaintenanceSwitch::UNKNOWN => "switch_not_known" }.freeze
    OUTCOMES = [ MaintenanceSwitch::SWITCHED, *MaintenanceSwitch::NOT_SWITCHED, *REASONS.keys ].freeze

    def execute(run, log)
      @switch = MaintenanceSwitch.new(run)
      too_late!(run) if @switch.expired?
      wait_for_rename!(run, log)
      tenant, name = run.root, @switch.tunnel
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, tenant, name)
        @switch.note!(began: true)
        recap = playbook(log, workspace, host, {}, check: false, file: "maintenance.yml", extra_vars: { "maintenance_app" => @switch.app, "maintenance_turn" => @switch.turn, "maintenance_answer" => @switch.answer&.to_playbook, "maintenance_renamed" => Maintenance.renamed })
        outcome, why = found(run, recap)
        ended(run, log, Instance.current.find_by!(tenant:, name:), outcome, why)
      end
    ensure
      read_after(run) unless @parked
    end

    private

    # The recovery ends one that waits (MaintenanceSwitch.expire!); this is for one that a worker takes first.
    def too_late!(run)
      @switch.note!(outcome: MaintenanceSwitch::TOO_LATE)
      run.update_columns(summary: @switch.words(MaintenanceSwitch::TOO_LATE))
      raise Runs::Failure.new("not_switched", @switch.words(MaintenanceSwitch::TOO_LATE))
    end

    # A rename that had its turn first (Runs::ApplyJob#take_turn!) changes the names, and what the tunnel reaches: this waits, parked, for as
    # long as a press stands. Under the same locks, so of two at once exactly one is first.
    def wait_for_rename!(run, log)
      rename = Run.transaction do
        Runs::RootTurn.take([ run.root, Maintenance.instance_of(@switch.app)&.tenant ].compact)
        Maintenance.rename_in_way(@switch)
      end or return

      @parked = true
      log.console("Waiting for #{rename.renamed_from}'s rename to end first.") unless run.log_lines.exists?([ "text LIKE ?", "Waiting for #{rename.renamed_from}'s rename%" ])
      raise Runs::Parked, RENAME_POLL
    end

    # The play's report, or what its recap leaves: it never got in, so nothing changed, or it stopped, and it isn't known.
    def found(run, recap)
      report = JSON.parse(play_messages(run, MARKER).last.to_s.delete_prefix(MARKER))
      return [ "origin", origin_reason(run) ] if report["outcome"] == "origin"

      OUTCOMES.include?(report["outcome"]) ? report.values_at("outcome", "why") : [ MaintenanceSwitch::UNKNOWN, nil ]
    rescue JSON::ParserError
      recap && recap.unreachable.positive? && recap.ok.zero? && recap.changed.zero? ? [ "unreachable", nil ] : [ MaintenanceSwitch::UNKNOWN, nil ]
    end

    # Why its app isn't ready to come back (TUNNEL-ORIGIN-CERT), in the console's own words.
    def origin_reason(run)
      problems = reported_origins(run, Array(@hostvars["cloudflare_tunnel_routes"]))
      problems.present? ? problems.first(3).map(&:words).join(" ") : "#{@switch.app}'s certificate couldn't be checked. Read the log, then try again."
    end

    def ended(run, log, tunnel, outcome, why)
      @switch.deciding do
        @switch.note!(outcome:, why: why.to_s.first(300).presence)
        if outcome == MaintenanceSwitch::SWITCHED
          Maintenance.switched!(@switch.app, tunnel, @switch.turn, by: run.started_by_label, answer: @switch.answer)
          @switch.audit!
        end
      end
      log.console("The instance said: #{why}.") if why.present?
      words = @switch.words(outcome)
      run.update_columns(summary: words)
      raise Runs::Failure.new(REASONS.fetch(outcome, "not_switched"), words) unless outcome == MaintenanceSwitch::SWITCHED

      log.console(words)
    end

    # A look at once, not in five minutes, at what is so.
    def read_after(run)
      Runs.read_tunnel!(tenant: run.root, name: @switch&.tunnel || run.parameters["instance"], actor: Audit::SYSTEM)
    rescue StandardError => e
      Rails.error.report(e, handled: true, source: "runs")
    end
  end
end
