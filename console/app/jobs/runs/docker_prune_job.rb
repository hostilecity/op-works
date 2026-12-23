module Runs
  # Remove unused images (SERVICE-TABS-DOCKER, FR-4.2), confirmed on the Docker tab: ansible/docker_prune.yml. Images that a
  # container uses stay, a stopped one's too, and so does the build cache. Not while a GitHub job runs there, which may have
  # just built or pulled one. A read follows, so the tab shows what is left.
  class DockerPruneJob < RunJob
    include AnsibleWork
    include DockerReport

    job_type "docker_prune"
    NEEDED = %w[github_app vm_access].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    MARKER = "OP_WORKS_DOCKER_PRUNE ".freeze
    READS_REPORTS = true

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      request = DockerRequest.new(instance: Instance.current.find_by(tenant:, name:), place: run)
      stop = request.stop(prune: true)
      stopped!(run, "refused", "#{stop} Nothing was removed.") if stop
      request.take_turn!(run)

      report = docker_report(run, log, "docker_prune.yml", MARKER)
      stopped!(run, "refused", "A GitHub job is running on #{name}. Nothing was removed.") if report["busy"]
      stopped!(run, "error", "#{report['error'].to_s.first(200)}.") if report["error"].present?

      count = report["removed"].to_i
      freed = report["bytes"].is_a?(Integer) ? " #{DockerRead.size(report['bytes'])} freed." : ""
      summary = count.zero? ? "No unused images were left." : "#{count} #{'image'.pluralize(count)} removed.#{freed}"
      run.update_columns(summary:)
      log.console(summary)
    ensure
      Runs.read_docker!(tenant:, name:, actor: Audit::SYSTEM) if report
    end
  end
end
