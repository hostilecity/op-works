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

    MARKER = "OP_WORKS_SIZES ".freeze

    def execute(run, log)
      project, name = run.parameters.values_at("project", "instance")
      in_workspace(run) do |workspace|
        run.update_columns(commit_sha: clone(log, workspace))
        host = ansible_host(log, workspace, project, name)
        recap = playbook(log, workspace, host, {}, check: false, file: "sizes.yml")
        raise Runs::Failure.new("check_failed", "The size check didn't finish#{": #{recap.unreachable} unreachable, #{recap.failed} failed" if recap}.") unless recap&.finished?

        sizes = reported(run)
        taken_at = Time.current
        rows = sizes.fetch("databases").map { |db, bytes| sample(run, "database", db, bytes, nil, taken_at) } +
               sizes.fetch("filesystems").map { |mount, size, used| sample(run, "filesystem", mount, used, size, taken_at) }
        SizeSample.insert_all!(rows) if rows.any?
        summary = "#{sizes['databases'].size} databases, #{sizes['filesystems'].size} filesystems measured."
        run.update_columns(summary:)
        log.console(summary)
      end
    end

    private

    # The play's report, from the debug line Ansible prints ("msg": "OP_WORKS_SIZES {...}"), checked for its shape.
    def reported(run)
      line = run.log_lines.where(stream: "out").where("text LIKE ?", "%\"msg\": \"#{MARKER}%").order(:position).last&.text
      raise Runs::Failure.new("error", "The play reported no sizes.") unless line

      sizes = JSON.parse(JSON.parse("{#{line.strip}}").fetch("msg").delete_prefix(MARKER))
      databases = sizes["databases"]
      filesystems = sizes["filesystems"]
      ok = databases.is_a?(Array) && databases.all? { _1.is_a?(Array) && _1.size == 2 && number?(_1[1]) } &&
           filesystems.is_a?(Array) && filesystems.all? { _1.is_a?(Array) && _1.size == 3 && number?(_1[1]) && number?(_1[2]) }
      raise Runs::Failure.new("error", "The play's report isn't the shape sizes.yml prints.") unless ok

      sizes
    rescue JSON::ParserError, KeyError
      raise Runs::Failure.new("error", "The play's report isn't the shape sizes.yml prints.")
    end

    def number?(value) = value.to_s.match?(/\A\d{1,19}\z/)

    def sample(run, kind, subject, bytes, capacity, taken_at)
      { project: run.project, name: run.parameters.fetch("instance"), kind:, subject: subject.to_s.first(255), bytes: bytes.to_i,
        capacity: capacity&.to_i, taken_at:, run_id: run.id }
    end
  end
end
