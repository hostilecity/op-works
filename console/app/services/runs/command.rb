module Runs
  # Runs one tool for a run (Terraform, Packer, Ansible, age, git) and streams its output into the run's log (FR-S.1).
  #
  # - The command is an argv array from code, never a string, so nothing reaches a shell; git options that would run
  #   another program are refused (review R71-15).
  # - The environment starts empty: only PATH, HOME, LANG and what the job passes (the secrets it injects, which RunLog
  #   masks) reach the process.
  # - One database connection per run (review R71-1): a reader thread only moves output lines onto a queue; this thread
  #   writes them to the log in batches and sends the run's heartbeat (on_tick) while the tool runs.
  # - The timeout is hard (review R71-4): the tool runs in its own process group, which is ended when the tool exits or
  #   the time is up, so a child that keeps the output open cannot outlive it.
  # - When the worker stops (a deploy), its current run is left to finish (P1-DEPLOY). Only if it is still running
  #   STOP_MARGIN (up to 10 minutes) before Solid Queue's shutdown timeout does every tool get SIGINT (interrupt_before), so Terraform stops
  #   cleanly and the run is recorded as interrupted rather than cut off by Docker's KILL.
  class Command
    # ssh-keygen (openssh-client, in the image): only a rebuild's own volumes run reads the key its first contact pinned
    # and, once that contact has succeeded, replaces one host's pinned key with it (VOLUME-REBUILD,
    # Runs::AnsibleWork#with_rebuilt_host_key).
    # gpgv: whether a list of ISOs is signed by the key the repository keeps (Runs::ImageSource).
    # ssh: only a reboot's looks at its instance (Runs::RebootJob), one fixed command each.
    TOOLS = %w[terraform packer ansible-playbook ansible-inventory ansible-galaxy age git ssh-keygen ssh gpgv].freeze
    BASE_ENV = { "PATH" => "/usr/local/bin:/usr/bin:/bin", "LANG" => "C.UTF-8" }.freeze
    # git options that set configuration or programs: with them git can run anything (an alias with "!", a hook path).
    GIT_REFUSED = /\A(?:-c|--config-env|--exec-path|-C|--upload-pack|--receive-pack|-u)(?:=|\z)|\A-c./
    BATCH = 200 # lines written per insert
    POLL = 0.2 # seconds between checks for output, the clock and the run
    GRACE = 5 # seconds for the group to end after TERM, and for the last output after the tool exits

    @running = {} # process group id => Command, for interrupt_all
    @lock = Mutex.new

    # Seconds before Solid Queue's shutdown timeout at which running tools are interrupted: time for Terraform to finish
    # its step, save state and release its lock before Solid Queue gives up on the job (review R74-9). At most half the
    # timeout, so a short one still lets the run go on first.
    STOP_MARGIN = 600

    class << self
      # Called when the worker is told to stop (config/initializers/solid_queue.rb): returns the waiting thread at once,
      # and interrupts the tools still running when only the margin of the shutdown timeout is left. The process exits
      # sooner, ending the thread, if every job finishes first.
      def interrupt_before(shutdown_timeout)
        margin = [ STOP_MARGIN, shutdown_timeout.to_f / 2 ].min
        Thread.new do
          sleep(shutdown_timeout.to_f - margin)
          interrupt_all
        end
      end

      # SIGINT to every running tool's process group, so Terraform finishes its current step and saves state.
      def interrupt_all
        @lock.synchronize { @running.dup }.each do |pgid, command|
          command.interrupted = true
          signal("INT", pgid)
        end
      end

      def track(pgid, command) = @lock.synchronize { @running[pgid] = command }

      def untrack(pgid) = @lock.synchronize { @running.delete(pgid) }

      # Signals a process group that may already be gone.
      def signal(name, pgid)
        Process.kill(name, -pgid)
        true
      rescue Errno::ESRCH, Errno::EPERM
        false
      end
    end

    attr_writer :interrupted

    # on_tick: called at least every tick_every while a tool runs; when it returns false (the run was ended elsewhere),
    # the tool is stopped and Runs::Ended is raised.
    def initialize(log, timeout: 2.hours, on_tick: nil, tick_every: Runs::HEARTBEAT_EVERY)
      @log = log
      @timeout = timeout
      @on_tick = on_tick
      @tick_every = tick_every
    end

    # Returns the exit status. Raises Runs::Failure (exit_status, with the status) when it is not zero, unless
    # allow_failure; Runs::Failure (interrupted) when the worker stopped it; Runs::Failure (error) on the timeout.
    #
    # stdout_to: a path the tool's standard output goes to (mode 0600) instead of the log, for output that is data, not
    # for reading, and may hold values the log must not (terraform show -json, P1-IMPORT). Errors still reach the log.
    #
    # quiet: nothing of it reaches the log, for a look repeated every few seconds whose failure is an answer too.
    #
    # into: a String its standard output is added to, for output that may be kept nowhere (a container's logs): not in the
    # log, and in no file. Its errors are dropped. Past INTO_MAX the tool is stopped.
    #
    # shown: the command as the log has it, where that is shorter.
    INTO_MAX = 8.megabytes
    def run(argv, env: {}, chdir:, allow_failure: false, stdout_to: nil, quiet: false, into: nil, shown: argv)
      quiet ||= !into.nil?
      check!(argv, env)
      @log.console("$ #{shown.join(' ')}#{' (output kept for the run, not shown)' if stdout_to}") unless quiet
      status = spawn(argv, BASE_ENV.merge("HOME" => chdir).merge(env), chdir, stdout_to, quiet, into)
      @log.console(status.zero? ? "Finished." : "Exited with status #{status}.") unless quiet
      raise Runs::Failure.new("interrupted", "the worker stopped #{argv.first}", exit_status: status) if @interrupted
      raise Runs::Failure.new("exit_status", "#{argv.first} exited with status #{status}", exit_status: status) unless status.zero? || allow_failure

      status
    end

    private

    def check!(argv, env)
      raise ArgumentError, "a command is an array of strings" unless argv.is_a?(Array) && argv.all?(String) && argv.any?
      raise ArgumentError, "#{argv.first} is not a worker tool" unless TOOLS.include?(argv.first)
      raise ArgumentError, "git options that run other programs are refused" if argv.first == "git" && argv.drop(1).any? { _1.match?(GIT_REFUSED) }
      raise ArgumentError, "the environment is a hash of strings" unless env.is_a?(Hash) && env.all? { |k, v| k.is_a?(String) && v.is_a?(String) }
    end

    def spawn(argv, env, chdir, stdout_to, quiet, into)
      output, writer = IO.pipe
      out = stdout_to ? [ stdout_to, File::WRONLY | File::CREAT | File::TRUNC, 0o600 ] : writer
      begin
        pid = Process.spawn(env, *argv, chdir:, unsetenv_others: true, pgroup: true, in: File::NULL, out:, err: quiet ? File::NULL : writer)
      rescue SystemCallError
        output.close # the tool didn't start: close both ends now, not at GC (review R76-12)
        raise
      ensure
        writer.close
      end
      waiter = Process.detach(pid)
      self.class.track(pid, self)
      begin
        follow(argv.first, output, waiter, pid, into)
      ensure
        self.class.signal("KILL", pid) # nothing the tool started outlives the run
        self.class.untrack(pid)
        output.close unless output.closed?
      end
    end

    # The run's own thread: writes output, beats, enforces the deadline, and ends the group once the tool has exited.
    def follow(tool, output, waiter, pgid, into)
      lines = Queue.new
      reader = Thread.new do
        into ? loop { lines << output.readpartial(64.kilobytes) } : output.each_line { |line| lines << line.chomp }
      rescue IOError
        nil # closed below: a child kept the output open after the tool exited
      ensure
        lines << :eof
      end
      clock = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
      deadline = clock.() + @timeout
      next_tick = clock.() + @tick_every
      exited_at = nil
      eof = false

      loop do
        # The output can end long before the tool does: at once, when it all goes to a file or nowhere. The clock and the
        # run are watched until the tool has exited too.
        waiter.join(POLL) if eof
        batch, eof = eof ? [ [], true ] : drain(lines)
        into ? batch.each { into << _1 } : (@log.out_lines(batch) if batch.any?)
        break if eof && !waiter.alive?

        now = clock.()
        if into && into.bytesize > INTO_MAX
          stop!(pgid, waiter, reader, output)
          raise Runs::Failure.new("error", "#{tool} gave more than #{INTO_MAX / 1.megabyte} MB and was stopped")
        end
        if now >= next_tick
          next_tick = now + @tick_every
          stop!(pgid, waiter, reader, output) && raise(Runs::Ended) if @on_tick && !@on_tick.call
        end
        if now >= deadline
          stop!(pgid, waiter, reader, output)
          raise Runs::Failure.new("error", "#{tool} ran longer than #{@timeout.inspect} and was stopped")
        end
        next if waiter.alive? || eof

        # The tool exited but its output is still open: a child holds it. End the group, then stop waiting.
        exited_at ||= (self.class.signal("TERM", pgid) && now) || now
        output.close if now - exited_at > GRACE && !output.closed?
      end
      reader.join
      waiter.value.exitstatus || 128 + waiter.value.termsig.to_i
    end

    # Up to BATCH lines, waiting up to POLL for the first. [lines, eof].
    def drain(lines)
      batch = []
      item = lines.pop(timeout: POLL)
      while item
        return [ batch, true ] if item == :eof

        batch << item
        break if batch.size >= BATCH

        item = lines.pop(timeout: 0)
      end
      [ batch, false ]
    end

    # TERM, a grace period, then KILL; then stop reading.
    def stop!(pgid, waiter, reader, output)
      self.class.signal("TERM", pgid)
      waiter.join(GRACE) || self.class.signal("KILL", pgid)
      output.close unless output.closed?
      reader.join(GRACE)
      true
    end
  end
end
