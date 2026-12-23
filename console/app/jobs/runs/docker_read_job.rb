module Runs
  # The Docker tab's read of one instance (SERVICE-TABS-DOCKER, FR-4.2), read-only: ansible/docker_read.yml, whose script
  # picks the fields on the instance, so no container's environment, command or label reaches the console. Then, for the
  # images it knows how to ask about, whether their tag has a newer build (Runs::ImageTags). Kept as the instance's
  # DockerRead. Hourly (DockerReadsJob), from Refresh, and after a restart or a clean-up.
  class DockerReadJob < RunJob
    include AnsibleWork
    include DockerReport

    job_type "docker_read"
    NEEDED = %w[github_app vm_access].freeze
    parameter :tenant, :tenant
    parameter :instance, :name
    limits_concurrency to: 1, key: ->(run_id) { "ansible:#{Run.find(run_id).parameters['instance']}" }, duration: 1.hour

    MARKER = "OP_WORKS_DOCKER ".freeze
    READS_REPORTS = true
    ANSIBLE_TIMEOUT = 10.minutes
    KINDS = %w[postgres app proxy other].freeze
    CONTAINER_STATES = %w[created running paused restarting removing exited dead].freeze
    HEALTH = %w[healthy unhealthy starting].freeze
    IMAGE = %r{\A[a-zA-Z0-9][a-zA-Z0-9._/:-]{0,254}(?:, older)?\z}
    DIGEST = /\Asha256:\h{64}\z/
    DISK = { "Images" => "images", "Build Cache" => "cache", "Local Volumes" => "volumes", "Containers" => "containers" }.freeze

    def execute(run, log)
      tenant, name = run.parameters.values_at("tenant", "instance")
      report = docker_report(run, log, "docker_read.yml", MARKER, unreached: -> { @recorded = DockerRead.record!(tenant:, name:, run:, state: "unreachable") })
      stopped!(run, "error", report["error"].to_s.first(200)) if report["error"].present?

      if report["active"] == true
        read = DockerRead.record!(tenant:, name:, run:, state: "running", found: found(report))
        summary = "#{read.containers.count(&:running?)} of #{read.containers.size} containers running."
      else
        DockerRead.record!(tenant:, name:, run:, state: "down")
        summary = "Docker isn't running on #{name}."
      end
      run.update_columns(summary:)
      log.console(summary)
    rescue Runs::Ended
      raise # cancelled or recovered: not a finding about Docker
    rescue StandardError
      DockerRead.record!(tenant: run.root, name: run.parameters.fetch("instance"), run:, state: "failed") unless @recorded
      raise
    end

    private

    # Only the fields the tab shows, each checked.
    def found(report)
      rows = Array(report["containers"]).grep(Hash).select { Runs::Parameters::CONTAINER.match?(_1["name"].to_s) }
      tags = ImageTags.new(beat: -> { @run.beat! || raise(Runs::Ended) })
      disk = report["disk"].to_h
      { "version" => report["version"].to_s[/\A\d+(\.\d+){1,3}/], "containers" => rows.map { container(_1, tags) },
        "disk" => DISK.to_h { |docker, ours| [ ours, bytes(disk.dig(docker, "bytes")) ] }.compact, "freed" => bytes(disk.dig("Images", "freed")),
        "unused" => Array(report["unused"]).grep(Hash).select { IMAGE.match?(_1["name"].to_s) }.map { { "name" => _1["name"], "bytes" => bytes(_1["bytes"]) } },
        "unused_count" => report["unused_count"].to_i }
    end

    def container(row, tags)
      image = row["image"].to_s[IMAGE]
      { "name" => row["name"], "kind" => row["kind"].presence_in(KINDS) || "other", "tier" => row["tier"].to_i, "state" => row["state"].presence_in(CONTAINER_STATES),
        "health" => row["health"].presence_in(HEALTH), "since" => time(row["since"]), "restarts" => row["restarts"].to_i, "image" => image,
        "newer" => (tags.newer?(image, Array(row["digests"]).grep(DIGEST)) if image && row["kind"] != "app"),
        "ports" => Array(row["ports"]).grep(Hash).filter_map { { "port" => _1["port"].to_i, "local" => _1["local"] == true } if _1["port"].to_i.between?(1, 65_535) }.first(20),
        "starts_itself" => row["starts_itself"] == true, "long_lived" => row["long_lived"] == true, "replaced" => row["replaced"] == true,
        "looks_up_names" => (row["looks_up_names"] if [ true, false ].include?(row["looks_up_names"])) }
    end

    def bytes(value) = (value if value.is_a?(Integer) && value >= 0)

    # Docker's zero time for one that never ran is none.
    def time(value) = Time.zone.parse(value.to_s)&.then { _1.utc.iso8601 if _1.year > 2000 }
  end
end
