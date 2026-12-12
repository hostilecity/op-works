module Runs
  # Database and disk sizes of one instance (P5-SIZES, FR-5.5): ansible-playbook sizes.yml from main, limited to its
  # host, read-only. The play prints one OP_WORKS_SIZES line, which this reads back from the log and keeps as
  # SizeSamples. Daily for every current instance (SizeChecksJob).
  class SizeCheckJob < RunJob
    include AnsibleWork

    job_type "size_check"
    NEEDED = %w[github vm_access].freeze
    parameter :project, :project
    parameter :instance, :name
    limits_concurrency to: 1, key: ->(run_id) { Run.find(run_id).then { "ansible:#{_1.project}:#{_1.parameters['instance']}" } }, duration: 1.hour

    MARKER = "OP_WORKS_SIZE ".freeze
    READS_REPORTS = true
    ERROR = "OP_WORKS_SIZES_ERROR ".freeze
    BIGINT = (2**63) - 1

    def execute(run, log)
      project, name = run.parameters.values_at("project", "instance")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, project, name)
        recap = playbook(log, workspace, host, {}, check: false, file: "sizes.yml")
        raise Runs::Failure.new("check_failed", "The size check didn't finish#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}.") unless recap&.finished?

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

    # The play's reports, one debug line per subject ("msg": "OP_WORKS_SIZE [kind, subject, bytes, capacity]"), each
    # checked for its shape. The run sets Ansible's default output, so the lines are the same whatever ansible.cfg says.
    def reported(run)
      messages = run.log_lines.where(stream: "out").where("text LIKE ?", "%\"msg\": \"OP_WORKS_SIZE%").order(:position).pluck(:text).map do |line|
        JSON.parse("{#{line.strip.delete_suffix(',')}}").fetch("msg")
      end
      @database_error = messages.find { _1.start_with?(ERROR) }&.then { JSON.parse(_1.delete_prefix(ERROR)).to_s.presence || "no message" }
      messages.select { _1.start_with?(MARKER) }.map do |message|
        row = JSON.parse(message.delete_prefix(MARKER))
        raise Runs::Failure.new("error", "The play's report isn't the shape sizes.yml prints.") unless shape?(row)

        row
      end
    rescue JSON::ParserError, KeyError, TypeError
      raise Runs::Failure.new("error", "The play's report isn't the shape sizes.yml prints.")
    end

    def shape?(row)
      row.is_a?(Array) && row.size == 4 && row[0].in?(SizeSample::KINDS) && row[1].is_a?(String) && row[1].present? && bytes?(row[2]) &&
        (row[0] == "database" ? row[3].nil? : bytes?(row[3]))
    end

    def bytes?(value) = value.is_a?(Integer) && value.between?(0, BIGINT)

    def sample(run, kind, subject, bytes, capacity, taken_at)
      { project: run.project, name: run.parameters.fetch("instance"), kind:, subject: subject.to_s.first(255), bytes: bytes.to_i,
        capacity: capacity&.to_i, taken_at:, run_id: run.id }
    end
  end
end
