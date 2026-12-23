module Runs
  # One container's last log lines, for the one page that asked (SERVICE-TABS-DOCKER; ADR 0003): the only run whose result
  # is in no log. It reads them over SSH into memory, hides what it can, and hands them over sealed (SealedHandover). They
  # are never in the database in a readable form, nor in a file, a log or an error's text. The run says how many it read.
  #
  # Hidden, in this order: on the instance the container's own secrets (lib/container_logs/read.py), here every service
  # secret the console has, then by shape (LogRedaction). Only then is a line cut, so none is shown in part.
  #
  # One fixed command over ssh, as a reboot's looks: a play takes longer than the page's request may wait, and Ansible
  # writes what a task returns to files.
  class ContainerLogsJob < RunJob
    include InstanceShell

    LINES = [ 200, 1000 ].freeze

    job_type "container_logs"
    parameter :tenant, :tenant
    parameter :instance, :name
    parameter :container, :container
    parameter :lines, :choice, in: LINES
    parameter :ask, :ask
    limits_concurrency to: 1, key: ->(run_id) { "container_logs:#{Run.find(run_id).parameters['instance']}" }, duration: 5.minutes

    SCRIPT = Rails.root.join("lib/container_logs/read.py").read.freeze
    TIMEOUT = 20.seconds
    LONGEST = 4_000
    MOST = 512.kilobytes
    # A line the instance had to cut may end in part of a secret, which nothing recognises. Hiding what is before it can
    # bring that end into what is shown, so it goes, after the hiding: as much as the longest secret, and no less than this.
    EDGE = 512
    # What the page says instead of lines, and the run.
    WORDS = {
      "unreached" => "%{instance} can't be reached.",
      "renaming" => "Finish %{instance}'s rename first.",
      "access" => "Set up Instance access first.",
      "gone" => "%{container} isn't on %{instance} now.",
      "docker" => "Docker isn't running on %{instance}.",
      "secret" => "A service secret can't be opened by the worker, so it can't be hidden. Set it again in Settings, Service secrets.",
      "logs" => "Its logs can't be read."
    }.freeze

    def execute(run, log)
      ask = run.parameters.fetch("ask")
      raise Runs::Failure.new("refused", "Nobody waited for them any more: nothing was read.") unless SealedHandover.waiting?(ask)

      answer = read(run)
      SealedHandover.deliver(ask, JSON.generate(answer)) # to_json makes < > & six bytes each
      if (problem = answer["error"])
        words = self.class.words(problem, run)
        run.update_columns(summary: words)
        raise Runs::Failure.new("error", words)
      end
      summary = "Read #{answer['lines'].size} #{'line'.pluralize(answer['lines'].size)}. They aren't kept."
      run.update_columns(summary:)
      log.console(summary)
      Run.transaction do
        Audit.record(actor: run.starter, action: Audit::Actions::CONTAINER_LOGS_SHOWN, target: run,
                     changes: { "instance" => run.parameters["instance"], "container" => run.parameters["container"], "lines" => answer["lines"].size })
      end
    rescue SealedHandover::Gone
      raise Runs::Failure.new("refused", "Nobody waited for them any more: they are gone."), cause: nil
    rescue SealedHandover::Busy
      raise Runs::Failure.new("error", "PostgreSQL's notifications are backed up: try again later."), cause: nil
    end

    def self.words(problem, run) = format(WORDS.fetch(problem), instance: run.parameters["instance"], container: run.parameters["container"])

    private

    # { "lines", "more" }, or { "error" }.
    def read(run)
      masker = service_secrets or return { "error" => "secret" }
      container, lines = run.parameters.values_at("container", "lines")
      status, out = shell(run.root, run.parameters["instance"], [ "sudo", "-n", "python3", "-c", SCRIPT, container, lines.to_s ], timeout: TIMEOUT)
      return { "error" => status.presence_in(WORDS.keys) || "logs" } if status.is_a?(String)

      given = parsed(out)
      return { "error" => given["error"].presence_in(WORDS.keys) || "logs" } unless given["lines"].is_a?(Array)

      hidden(given, masker)
    end

    # No error of its own may carry a piece of it.
    def parsed(out)
      given = JSON.parse(out)
      given.is_a?(Hash) ? given : {}
    rescue JSON::ParserError, EncodingError
      {}
    end

    def hidden(given, masker)
      rows = given["lines"].grep(Array).last(LINES.max)
      texts = LogRedaction.lines(rows.map { |_, text| masker.call(text.to_s.scrub) })
      texts = rows.zip(texts).map { |(_, _, cut), text| (cut ? text[0...-[ masker.longest, EDGE ].max].to_s : text).first(LONGEST) }
      room = MOST
      kept = rows.zip(texts).reverse.take_while { |_, text| (room -= text.bytesize + 32) >= 0 }.reverse
      { "lines" => kept.map { |(time, _), text| [ time.to_s[/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\z/], text ] }, "more" => given["more"] == true || kept.size < rows.size }
    end

    # Every one the console has, or nil when one can't be opened, since it couldn't be hidden then. One too short to mask
    # without hiding ordinary words can't be.
    def service_secrets
      values = ServiceSecret.all.flat_map { _1.value.to_s.split(/\r?\n/) }.select { _1.length >= RunLog::Masker::MIN_LENGTH }
      RunLog::Masker.new({}).tap { |masker| values.uniq.each { masker.add("hidden", _1) } }
    rescue CredentialBox::Unreadable, CredentialBox::NoKey
      nil
    end
  end
end
