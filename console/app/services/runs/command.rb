module Runs
  # Runs one tool for a run (Terraform, Packer, Ansible, restic) and streams its output into the run's log (FR-S.1).
  # The command is an argv array, never a string, so nothing reaches a shell. The environment starts empty: only PATH,
  # HOME, LANG and what the job passes (the secrets it injects, which RunLog masks) reach the process.
  class Command
    TOOLS = %w[terraform packer ansible-playbook ansible-galaxy restic git].freeze
    BASE_ENV = { "PATH" => "/usr/local/bin:/usr/bin:/bin", "LANG" => "C.UTF-8" }.freeze

    def initialize(log, timeout: 2.hours)
      @log = log
      @timeout = timeout
    end

    # Returns the exit status. Raises Runs::Failure (exit_status) when it is not zero, unless allow_failure.
    def run(argv, env: {}, chdir:, allow_failure: false)
      raise ArgumentError, "a command is an array of strings" unless argv.is_a?(Array) && argv.all?(String) && argv.any?
      raise ArgumentError, "#{argv.first} is not a worker tool" unless TOOLS.include?(argv.first)

      @log.console("$ #{argv.join(' ')}")
      status = spawn(argv, BASE_ENV.merge("HOME" => chdir).merge(env), chdir)
      @log.console(status.zero? ? "Finished." : "Exited with status #{status}.")
      raise Runs::Failure.new("exit_status", "#{argv.first} exited with status #{status}") unless status.zero? || allow_failure

      status
    end

    private

    # Output is read on its own thread, so a command that hangs without printing still meets the deadline.
    def spawn(argv, env, chdir)
      Open3.popen2e(env, *argv, chdir:, unsetenv_others: true, pgroup: true) do |stdin, output, waiter|
        stdin.close
        reader = Thread.new { ActiveRecord::Base.connection_pool.with_connection { output.each_line { |line| @log.out(line.chomp) } } }
        unless waiter.join(@timeout)
          Process.kill("TERM", -waiter.pid)
          waiter.join(10) || Process.kill("KILL", -waiter.pid)
          reader.join
          raise Runs::Failure.new("error", "#{argv.first} ran longer than #{@timeout.inspect} and was stopped")
        end
        reader.join
        waiter.value.exitstatus || 128 + waiter.value.termsig.to_i
      end
    end
  end
end
