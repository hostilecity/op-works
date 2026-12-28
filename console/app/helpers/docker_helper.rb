# The Docker tab (SERVICE-TABS-DOCKER; mockups services-v3-docker*.html): a line for each container, its restarts and logs,
# and what Docker keeps on the disk.
module DockerHelper
  KINDS = { "postgres" => "PostgreSQL", "app" => "App", "proxy" => "Proxy", "other" => nil }.freeze
  DISK = { "images" => "Images", "cache" => "Build cache", "volumes" => "Volumes", "containers" => "Containers" }.freeze
  TROUBLE = { unhealthy: "Its health check is failing.", names: "It can't look up names. %s" }.freeze

  # One status line: level nil while it goes on. again: the dialog its Retry opens. run: for Details.
  Line = Data.define(:level, :words, :run, :again, :refresh) do
    def initialize(again: nil, refresh: false, **rest) = super
  end

  def docker_read = defined?(@docker_read) ? @docker_read : (@docker_read = DockerRead.for(@instance))

  def docker_request = @docker_request ||= DockerRequest.new(instance: @instance)

  # Its latest run of a type since the instance was made, or nil.
  def docker_run(job_type)
    (@docker_runs ||= {})[job_type] ||= Run.where(job_type:, root: @instance.tenant).where("parameters->>'instance' = ?", @instance.name).order(:id).last
  end

  def docker_reading = docker_run("docker_read")&.then { _1 unless _1.finished? }

  def docker_working?(job_type) = docker_run(job_type)&.then { !_1.finished? } || false

  def docker_under_way? = docker_reading.present? || DockerRequest::JOBS.any? { docker_working?(_1) }

  # A restart's line: under way, done for 10 minutes, or how it failed until the next.
  def docker_restart_line
    run = docker_run("services_restart") or return
    again = { dialog: "restart", container: run.parameters["container"] }.compact
    if !run.finished?
      Line.new(level: nil, words: docker_waits(run, "Restart") || "Restarting #{run.parameters['container'] || docker_containers(docker_read&.restarted.to_a.size)}…", run:)
    elsif run.succeeded? then docker_done(run)
    elsif docker_unknown?(run)
      Line.new(level: :fail, words: "The console can't tell whether #{run.parameters['container'] ? "#{run.parameters['container']} is" : 'they are all'} back.", run:, refresh: true) unless docker_read&.found_at&.>(run.finished_at)
    else Line.new(level: :fail, words: docker_sentence(run.why&.sentence || run.summary || run.failure_text), run:, again:)
    end
  end

  def docker_prune_line
    run = docker_run("docker_prune") or return
    return if !run.finished?

    run.succeeded? ? docker_done(run) : Line.new(level: :fail, words: docker_sentence(run.why&.sentence || run.summary || run.failure_text), run:, again: { dialog: "images" })
  end

  # What the last read says when it isn't Docker's state now.
  def docker_read_line
    read = docker_read or return
    from = with_times(" This is from %s.", docker_when(read.found_at)) if read.found_at
    if read.unreachable? then Line.new(level: :fail, words: safe_join([ "#{@instance.name} can't be reached.", from ].compact), run: read.run, refresh: true)
    elsif read.failed? then Line.new(level: :fail, words: safe_join([ "The last read failed.", from ].compact), run: read.run, refresh: true)
    elsif read.down? then Line.new(level: :fail, words: "Docker isn't running on #{@instance.name}.", run: read.run, again: ({ dialog: "restart" } unless docker_request.console?))
    end
  end

  def docker_when(time) = local_time(time, days_ago(time).zero? ? :near : :moment)

  def docker_containers(count) = count.zero? ? "Docker" : pluralize(count, "container")

  def docker_counts(containers)
    restarting, rest = containers.partition(&:restarting?)
    running, stopped = rest.partition(&:running?)
    [ [ running, "running" ], [ restarting, "restarting" ], [ stopped, "stopped" ] ].filter_map { |list, word| "#{list.size} #{word}" if list.any? }.join(", ")
  end

  def docker_kind(container) = container.rollback? ? "App, kept for rollback" : KINDS[container.kind]

  # A container's row: [its tile's colour, its status's kind, the status].
  def docker_row(container)
    words, dot = docker_state(container)
    color, kind = if dot == "bad" then %i[red bad]
    elsif container.trouble then %i[amb warn]
    elsif dot == "off" then %i[gry off]
    elsif words == "Starting" then %i[blu run]
    else %i[grn ok]
    end
    [ color, kind, words ]
  end

  # [words, the dot's class]
  def docker_state(container)
    return [ "Restarting", "bad" ] if container.restarting?
    return [ "Unhealthy", "bad" ] if container.trouble == :unhealthy
    return [ { "created" => "Never started", "paused" => "Paused" }.fetch(container.state, "Stopped"), "off" ] unless container.state == "running"

    [ { "healthy" => "Healthy", "starting" => "Starting" }.fetch(container.health, "Running"), nil ]
  end

  def docker_since(container)
    return if container.since.nil? || container.restarting?

    container.running? ? "Up #{time_ago_in_words(container.since)}" : "#{time_ago_in_words(container.since)} ago"
  end

  def docker_trouble(container)
    return unless container.trouble
    return "It keeps stopping. It has restarted #{pluralize(container.restarts, 'time')}." if container.trouble == :restarting

    format(TROUBLE.fetch(container.trouble), docker_names_fix(container))
  end

  # What has it look up names again: nothing here restarts the console's own containers. A deploy makes the app's anew, and
  # leaves the others as they are.
  def docker_names_fix(container)
    return "Restart it to fix that." unless docker_request.console?

    container.kind == "app" ? "The next deploy fixes that." : "Restart it by hand."
  end

  def docker_ports(container)
    container.ports.map { "#{_1['port']}#{', from the instance only' if _1['local']}" }.to_sentence.presence || "None"
  end

  # Why nothing can be restarted, each integration it names linked to its page.
  def docker_blocked_words(blocked)
    links = { "Instance access" => "vm_access", "GitHub" => Integrations::GithubApp::KEY }
    return blocked unless blocked.start_with?("Set up ")

    safe_join(blocked.split(/(#{links.keys.join('|')})/).map { |part| links[part] ? link_to(part, edit_integration_path(links[part])) : part })
  end

  def docker_restarts?(container) = container.restartable? && docker_request.stop.nil? && !docker_working?("services_restart")

  def docker_size(bytes) = DockerRead.size(bytes)

  # [[key, words, bytes, percent], …] and the total.
  def docker_disk(read)
    sizes = DISK.map { |key, label| [ key, label, read.disk[key].to_i ] }
    total = sizes.sum(&:last)
    [ sizes.map { |key, label, bytes| [ key, label, bytes, total.zero? ? 0 : (bytes * 100.0 / total).round(1) ] }, total ]
  end

  # What on main needs Docker, by title.
  def docker_needed_by(marketplace) = marketplace.current.keys.filter_map { marketplace.catalog.entries[_1] }.select { _1.depends_on.include?("docker") }

  # A log line with what was hidden marked. Escaped: it is whatever the container printed.
  def docker_log_line(text) = safe_join(text.split(/(\[hidden\])/).map { _1 == LogRedaction::HIDDEN ? tag.span(_1, class: "rd") : _1 })

  def docker_log_error?(text) = text.match?(/\b(?:error|exception|fatal|panic)\b/i)

  private

  # What a run waits for, or nil.
  def docker_waits(run, what)
    return if run.running? && !run.parked?

    change = docker_request.waits_for
    return "#{what} starts after the #{RebootRequest::DOING.fetch(change.kind).last}" if change

    ahead = Run.where(state: %w[queued running], root: run.root, id: ...run.id).where("parameters->>'instance' = ?", @instance.name).order(:id).last
    noun = ahead && (RebootBoard::WRITERS[ahead.job_type] || (Reboot.noun(ahead) if Reboot::JOBS.include?(ahead.job_type)) || { "maintenance" => "maintenance switch" }[ahead.job_type] || ("check" if RebootBoard::READS.include?(ahead.job_type)))
    "#{what} starts after the running #{noun}" if noun
  end

  def docker_done(run) = (Line.new(level: :ok, words: with_local_times(run.summary), run:) if run.finished_at > DockerRequest::SHOWN_FOR.ago)

  def docker_unknown?(run) = Runs::ServicesRestartJob.unknown?(run)

  def docker_sentence(words) = words.to_s.end_with?(".") ? words : "#{words}."
end
