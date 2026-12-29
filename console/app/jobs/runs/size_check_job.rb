module Runs
  # Database and disk sizes of one instance (P5-SIZES, FR-5.5): ansible-playbook sizes.yml from main, limited to its
  # host, read-only. The play prints one OP_WORKS_SIZES line, which this reads back from the log and keeps as
  # SizeSamples. Daily for every current instance (SizeChecksJob), and once a request's apply created one (Runs::ApplyJob):
  # with no volumes and no services, nothing else would log in to it that day, so its SSH host key wouldn't be pinned and
  # it couldn't be renamed (Runs::RenameAnsible#reach).
  class SizeCheckJob < RunJob
    include AnsibleWork

    job_type "size_check"
    NEEDED = %w[github_app vm_access].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 2.hours

    MARKER = "OP_WORKS_SIZE ".freeze
    READS_REPORTS = true
    ERROR = "OP_WORKS_SIZES_ERROR ".freeze
    BIGINT = (2**63) - 1

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        created = creating_request(tenant, name)
        host = ansible_host(log, workspace, tenant, name, by_name: created.present?)
        first_contact!(log, workspace, host, created, tenant, name) if created
        recap = playbook(log, workspace, host, {}, check: false, file: "sizes.yml")
        raise Runs::Failure.new("check_failed", "The size check didn't finish#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}.") unless recap&.finished?

        signed_in!(tenant, name)
        play_messages(run, SystemDisk::MARKER).filter_map { SystemDisk.parse(_1) }.last&.then { SystemDisk.record!(tenant:, name:, reading: _1) }
        play_messages(run, FoundCopy.marker).filter_map { FoundCopy.parse(_1) }.last&.then { FoundCopy.record!(tenant:, name:, copies: _1) }
        taken_at = Time.current
        rows = reported(run).map { |kind, subject, bytes, capacity| sample(run, kind, subject, bytes, capacity, taken_at) }
        SizeSample.insert_all!(rows) if rows.any?
        counts = rows.group_by { _1[:kind] }.transform_values(&:size)
        summary = "#{counts.fetch('database', 0)} databases, #{counts.fetch('filesystem', 0)} filesystems measured."
        summary += " The databases couldn't be read: #{@database_error}" if @database_error
        run.update_columns(summary:)
        log.console(summary)
      end
    end

    private

    # It let the console in, so it has the saved key, however it got it (Integrations::InstanceAccess.with_earlier_key).
    def signed_in!(tenant, name)
      public_key = Integrations::Checks::VmAccess.public_key(@credentials.fetch("vm_access")) or return
      Instance.where(tenant:, name:).update_all(console_key: Integrations::InstanceAccess.fingerprint(public_key))
    end

    # A new instance: at the address its guest tools report, once it has one (AnsibleWork#reach_vm!), and once its first boot
    # is done. Its key is pinned as any new instance's is. One the inventory has another name for is reached by that name.
    def first_contact!(log, workspace, host, created, tenant, name)
      return unless own_name?(host, created)

      open_vsphere!(log)
      reach_vm!(log, host, created, Tenant.by_key(tenant), name, stopped: "nothing was measured")
      booted = playbook(log, workspace, host, {}, check: false, file: "first_boot.yml")
      refuse_unreached!(name)
      raise Runs::Failure.new("check_failed", "#{name}'s first boot didn't finish: nothing was measured.") unless booted&.finished?
    end

    # Only a new instance's check needs vSphere, so any other goes on without it.
    def open_vsphere!(log)
      vsphere = Integration.for("vsphere")
      raise Runs::Failure.new("error", "The ESXi host isn't set up in Settings, Integrations: nothing was measured") unless vsphere.set_up?

      password = vsphere.credential
      log.add_secret("vsphere_password", password)
      @integrations = @integrations.merge("vsphere" => vsphere)
      @credentials = @credentials.merge("vsphere" => password)
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      raise Runs::Failure.new("error", "the ESXi host's credential can't be opened by this worker: test it in Settings. Nothing was measured")
    end

    # The play's reports, one debug line per subject ("msg": "OP_WORKS_SIZE [kind, subject, bytes, capacity]"), each
    # checked for its shape. The run sets Ansible's default output, so the lines are the same whatever ansible.cfg says.
    def reported(run)
      lines = run.log_lines.where(stream: "out").where("text LIKE ?", "%\"msg\": \"OP_WORKS_SIZE%").order(:position).pluck(:text)
      messages = lines.map { JSON.parse("{#{_1.strip.delete_suffix(',')}}").fetch("msg") }
      @database_error = messages.find { _1.start_with?(ERROR) }&.then { JSON.parse(_1.delete_prefix(ERROR)).to_s.presence || "no message" }
      messages.select { _1.start_with?(MARKER) }.map do |message|
        row = JSON.parse(message.delete_prefix(MARKER))
        raise Runs::Failure.new("error", "The play's report isn't the shape sizes.yml prints.") unless shape?(row)

        row
      end
    rescue JSON::ParserError, KeyError, TypeError
      refuse_cut!(run, MARKER, lines)
      raise Runs::Failure.new("error", "The play's report isn't the shape sizes.yml prints.")
    end

    def shape?(row)
      row.is_a?(Array) && row.size == 4 && row[0].in?(SizeSample::KINDS) && row[1].is_a?(String) && row[1].present? && bytes?(row[2]) &&
        (row[0] == "database" ? row[3].nil? : bytes?(row[3]))
    end

    def bytes?(value) = value.is_a?(Integer) && value.between?(0, BIGINT)

    def sample(run, kind, subject, bytes, capacity, taken_at)
      { tenant: run.root, name: run.parameters.fetch("instance"), kind:, subject: subject.to_s.first(255), bytes: bytes.to_i,
        capacity: capacity&.to_i, taken_at:, run_id: run.id }
    end
  end
end
