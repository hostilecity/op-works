require "rails_helper"
require "open3"

# bin/deploy-pause, the deploy hooks' call to the console (P1-DEPLOY), against a stand-in for curl that records what it
# was asked and answers as told.
RSpec.describe "bin/deploy-pause" do
  let(:dir) { Dir.mktmpdir }
  let(:token) { "deploy-token-#{'y' * 40}" }
  let(:base_env) do
    { "PATH" => "#{dir}:#{ENV.fetch('PATH')}", "DEPLOY_HOST" => "console-vm.lan", "ORIGIN_HOST" => "console-origin.example.com",
      "DEPLOY_TOKEN" => token, "KAMAL_VERSION" => "a" * 40, "FAKE_LOG" => "#{dir}/log" }
  end

  before do
    File.write("#{dir}/curl", <<~SH)
      #!/usr/bin/env bash
      # Records its arguments and the header file it was given, writes FAKE_BODY to -o, prints FAKE_CODE, exits FAKE_EXIT.
      printf '%s\\n' "$@" > "$FAKE_LOG"
      out=""
      while [ $# -gt 0 ]; do
        case "$1" in
          -o) out="$2"; shift ;;
          -H) [[ "$2" == @* ]] && cp "${2#@}" "$FAKE_LOG.headers"; shift ;;
          --cacert) cp "$2" "$FAKE_LOG.ca"; shift ;;
        esac
        shift
      done
      [ -n "$out" ] && printf '%s' "${FAKE_BODY:-}" > "$out"
      [ "${FAKE_EXIT:-0}" = 0 ] || { echo "curl: (${FAKE_EXIT}) failed to connect" >&2; exit "$FAKE_EXIT"; }
      printf '%s' "${FAKE_CODE:-200}"
    SH
    File.chmod(0o755, "#{dir}/curl")
  end

  after { FileUtils.remove_entry(dir) }

  def call(action, **env)
    output, status = Open3.capture2e(base_env.merge(env.transform_keys(&:to_s)), Rails.root.join("bin/deploy-pause").to_s, action)
    [ output, status.exitstatus ]
  end

  def args = File.read("#{dir}/log").lines(chomp: true)

  it "pauses on the origin over the LAN, trusting Cloudflare's Origin CA, with the token in a file and not the command line" do
    output, status = call("pause", FAKE_BODY: '{"paused":true}')
    expect(status).to eq(0)
    expect(output).to include('Runs paused: {"paused":true}')
    expect(args).to include("https://console-origin.example.com/deploy/pause?revision=#{'a' * 40}", "console-origin.example.com:443:console-vm.lan:443", "=https", "POST")
    expect(args.join(" ")).not_to include(token)
    expect(File.read("#{dir}/log.headers")).to eq("Authorization: Bearer #{token}\n")
    expect(File.read("#{dir}/log.ca")).to include("BEGIN CERTIFICATE").and(satisfy { _1.scan("BEGIN CERTIFICATE").size == 2 })
  end

  it "stops the deploy on a 409 or a refused token, and says what to do" do
    output, status = call("pause", FAKE_CODE: "409", FAKE_BODY: '{"busy_runs":[{"id":7,"job_type":"apply"}]}')
    expect(status).to eq(1)
    expect(output).to include("::error::the console refused the deploy: a run that changes infrastructure is running (apply). Run the deploy again", '"job_type":"apply"')
    output, status = call("pause", FAKE_CODE: "401")
    expect([ status, output ]).to match([ 1, /refused DEPLOY_TOKEN/ ])
    expect(call("pause", FAKE_CODE: "500").last).to eq(1)
    expect(call("pause", FAKE_EXIT: "28").last).to eq(1) # a timeout is not "no console"
  end

  # A Terraform change's CI takes about a minute, so the deploy after it can meet the change's own apply (2026-12-22).
  describe "with DEPLOY_PAUSE_WAIT" do
    let(:busy) { '{"busy_runs":[{"id":7,"job_type":"apply"}]}' }

    # Answers each ask with the next of answers (a code, or "exit N"), the last one from then on, and records its URL.
    # sleep takes no time but moves the script's clock, bash's SECONDS, on by what it was asked for (when waited for, as
    # the script runs it beside itself).
    def wait_through(*answers, action: "pause", seconds: "1800")
      File.write("#{dir}/answers", answers.join("\n") + "\n")
      File.write("#{dir}/curl", <<~SH)
        #!/usr/bin/env bash
        n=$(($(cat "#{dir}/n" 2> /dev/null || echo 0) + 1)); echo "$n" > "#{dir}/n"
        while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift ;; https://*) echo "$1" >> "#{dir}/urls" ;; esac; shift; done
        answer="$(sed -n "${n}p" "#{dir}/answers")"; [ -n "$answer" ] || answer="$(tail -1 "#{dir}/answers")"
        [[ "$answer" != exit* ]] || exit "${answer#exit }"
        [ "$answer" != 409 ] || printf '%s' '#{busy}' > "$out"
        printf '%s' "$answer"
      SH
      File.write("#{dir}/env", <<~SH)
        sleep() { echo "$1" >> "#{dir}/slept"; echo "$1" > "#{dir}/tick"; }
        wait() { local ended=0; builtin wait "$@" || ended=$?; [ ! -f "#{dir}/tick" ] || { SECONDS=$((SECONDS + $(cat "#{dir}/tick"))); rm "#{dir}/tick"; }; return "$ended"; }
      SH
      %w[n urls slept].each { FileUtils.rm_f("#{dir}/#{_1}") }
      call(action, DEPLOY_PAUSE_WAIT: seconds, BASH_ENV: "#{dir}/env")
    end

    def slept = File.exist?("#{dir}/slept") ? File.readlines("#{dir}/slept", chomp: true).map(&:to_i) : []

    def urls = File.readlines("#{dir}/urls", chomp: true)

    it "waits for a run that ends in time, saying each minute what it waits for, then pauses" do
      output, status = wait_through("409", "409", "200")
      expect([ status, output ]).to match([ 0, /Runs paused/ ])
      expect(output.scan("Waiting: a run that changes infrastructure is running (apply). Asking again in a minute").size).to eq(2)
      expect(slept).to eq([ 60, 60 ])
      expect(urls.map { _1.include?("again=1") }).to eq([ false, true, true ])
      expect(urls.last).to end_with("/deploy/pause?revision=#{'a' * 40}&again=1")
    end

    it "goes on only with the console's yes once it has said a run is going, whatever it answers in between" do
      output, status = wait_through("409", "502", "503", "504", "404", "500", "429", "exit 6", "exit 7", "exit 28", "409", "200")
      expect([ status, output ]).to match([ 0, /Runs paused/ ])
      expect(slept.size).to eq(11)
      expect(output).not_to include("deploying without")
    end

    it "refuses at the end of the wait, whatever the last answer, and records that refusal" do
      [ "409", "502", "404", "500", "exit 7", "exit 28" ].each do |last|
        output, status = wait_through("409", last)
        expect([ status, output ]).to match([ 1, /::error::the console refused the deploy: .* after 30 minutes of waiting/ ]), last
        expect(output).not_to include("deploying without"), last
        expect(output).to include('use Run workflow on main with "skip pause", after cancelling any deploy that is waiting'), last
        expect(slept.sum).to be_between(1790, 1800), last
        expect(urls.values_at(0, -1).join).not_to include("again=1")
        expect(urls[1..-2]).to all(include("again=1"))
      end
    end

    it "stops at once when the token is refused, and doesn't wait when no run was said to be going" do
      expect(wait_through("409", "401")).to match([ /refused DEPLOY_TOKEN/, 1 ])
      expect(wait_through("502")).to match([ /the console is down/, 0 ])
      expect(wait_through("exit 7")).to match([ /no console answered/, 0 ])
      expect(wait_through("exit 28")).to match([ /couldn't reach/, 1 ])
      expect(slept).to eq([])
    end

    # Whether a process ends within a few seconds: on a busy machine it isn't gone the moment its shell is. One that is dead and only
    # waits to be collected has ended: in CI's container process 1 is "tail -f /dev/null", which never collects what its shell left it.
    def gone?(pid, within: 5)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + within
      loop do
        Process.kill(0, pid)
        return true if dead?(pid)
        return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.05
      end
    rescue Errno::ESRCH
      true
    end

    # On Linux; elsewhere process 1 collects them.
    def dead?(pid)
      File.read("/proc/#{pid}/stat")[/\) (\S)/, 1] == "Z"
    rescue Errno::ENOENT, Errno::ESRCH
      false
    end

    it "tells a dead process that nobody collected from one that goes on" do
      pid = Process.spawn("sleep", "300")
      expect(gone?(pid, within: 0)).to be(false)
      Process.kill(:KILL, pid)
      expect(gone?(pid)).to be(true)
    ensure
      Process.wait(pid)
    end

    # GitHub signals only the step's shell on a cancel: what survived it paused runs again after the clean-up.
    it "ends at once when the workflow's step is cancelled, while it waits or asks, leaving nothing behind" do
      step = YAML.safe_load_file(Rails.root.join("../.github/workflows/deploy.yml"), aliases: true).dig("jobs", "deploy", "steps").find { _1["run"].to_s.include?("bin/deploy-pause pause") }
      File.write("#{dir}/step", step["run"])
      answering = File.read("#{dir}/curl")
      %w[INT TERM].product([ answering, "#!/bin/sh\necho $$ > #{dir}/pid\nexec sleep 300\n" ]).each do |signal, curl|
        File.write("#{dir}/curl", curl)
        File.write("#{dir}/sleep", "#!/bin/sh\necho $$ > #{dir}/pid\nexec /bin/sleep 300\n")
        File.chmod(0o755, "#{dir}/sleep")
        FileUtils.rm_f("#{dir}/pid")
        shell = Process.spawn(base_env.merge("FAKE_CODE" => "409", "DEPLOY_PAUSE_WAIT" => "1800"), "bash", "--noprofile", "--norc", "-eo", "pipefail", "#{dir}/step", chdir: Rails.root.to_s, %i[out err] => "#{dir}/out")
        Timeout.timeout(10) { sleep 0.05 until File.size?("#{dir}/pid") }
        Process.kill(signal, shell)
        Timeout.timeout(5) { Process.wait(shell) }
        expect($?.exitstatus).to eq(130), File.read("#{dir}/out")
        expect(gone?(Integer(File.read("#{dir}/pid")))).to be(true)
      end
    end

    # Seen on main (2026-12-29): a signal between the start of curl and the script's next command left it running.
    it "leaves nothing behind when it is cancelled the moment it has started something" do
      File.write("#{dir}/curl", "#!/bin/sh\nexec sleep 300\n")
      File.write("#{dir}/env", <<~SH)
        set -T
        trap 'started="$(jobs -pr)"; if [ -n "$started" ] && [ ! -s "#{dir}/pid" ]; then echo "$started" > "#{dir}/pid"; kill -"$SIGNAL" $$; fi' DEBUG
      SH
      %w[INT TERM].each do |signal|
        FileUtils.rm_f("#{dir}/pid")
        _, status = Timeout.timeout(20) { call("pause", DEPLOY_PAUSE_WAIT: "1800", BASH_ENV: "#{dir}/env", SIGNAL: signal) }
        started = Integer(File.read("#{dir}/pid"))
        expect([ status, gone?(started) ]).to eq([ 130, true ])
      ensure
        Process.kill(:KILL, started) if started && !gone?(started, within: 0)
      end
    end

    # Before the script has its trap, bash leaves a SIGINT to the program it waits for, and goes on (2026-12-29).
    it "ends at once when it is cancelled while the first program it runs is running" do
      %w[mktemp mkdir cat mkfifo].each do |name|
        File.write("#{dir}/#{name}", "#!/bin/sh\n[ -e '#{dir}/sent' ] || { touch '#{dir}/sent'; kill -\"$SIGNAL\" \"$PPID\"; }\nPATH=/usr/bin:/bin exec #{name} \"$@\"\n")
        File.chmod(0o755, "#{dir}/#{name}")
      end
      %w[INT TERM].each do |signal|
        FileUtils.rm_f("#{dir}/sent")
        expect(Timeout.timeout(20) { call("pause", SIGNAL: signal, TMPDIR: dir) }).to eq([ "Stopped.\n", 130 ])
        expect(File.exist?("#{dir}/sent")).to be(true)
        expect(File.exist?("#{dir}/log")).to be(false) # nothing was asked
        expect(Dir["#{dir}/deploy-pause.*"]).to eq([])
      end
    end

    # A signal that comes as bash's wait begins is acted on only once that is over: too seldom to try here.
    it "never waits for what still runs" do
      File.write("#{dir}/curl", "#!/bin/sh\nsleep 0.3\nprintf 200\n")
      File.write("#{dir}/env", %(wait() { [ -z "$(jobs -pr)" ] || touch "#{dir}/waited"; builtin wait "$@"; }\n))
      expect(call("pause", BASH_ENV: "#{dir}/env")).to match([ /Runs paused/, 0 ])
      expect(File.exist?("#{dir}/waited")).to be(false)
    end

    # bash loses a signal now and then that comes during one (67 of 1,500 SIGINTs, 12 of 1,500 SIGTERMs): too seldom, too.
    it "has no command substitution where a cancel must be answered" do
      script = Rails.root.join("bin/deploy-pause").read
      cancellable = script[/^trap stop INT TERM\n.*?^done$/m].lines.grep_v(/^\s*#/).join + script[/^stoppable\(\) \{.*?^\}$/m]
      expect(cancellable).to include("while true; do", "stoppable curl", "stoppable sleep")
      expect(cancellable).not_to match(/\$\((?!\()|`/)
    end

    it "asks once without a wait, as Kamal's hook does, or to resume" do
      expect(wait_through("409", seconds: "").last).to eq(1)
      expect(wait_through("409", seconds: "soon").last).to eq(1)
      expect(wait_through("409", action: "resume").last).to eq(0)
      expect(urls.size).to eq(1)
      expect(slept).to eq([])
    end
  end

  it "lets the first deploy go on when no console answers or the release has no pause yet" do
    output, status = call("pause", FAKE_EXIT: "7")
    expect([ status, output ]).to match([ 0, /no console answered on console-vm.lan:443/ ])
    output, status = call("pause", FAKE_CODE: "404")
    expect([ status, output ]).to match([ 0, /has no deploy pause \(404/ ])
  end

  it "lets a deploy replace a console that is down behind kamal-proxy, so a rollback still works (R74-2)" do
    %w[502 503 504].each do |code|
      output, status = call("pause", FAKE_CODE: code)
      expect([ status, output ]).to match([ 0, /the console is down \(#{code} from kamal-proxy\)/ ]), code
    end
  end

  it "deploys without a pause when skip pause was chosen, calling nothing" do
    output, status = call("pause", DEPLOY_SKIP_PAUSE: "true")
    expect([ status, output ]).to match([ 0, /deploying without pausing runs/ ])
    expect(File.exist?("#{dir}/log")).to be(false)
    expect(call("resume", DEPLOY_SKIP_PAUSE: "true").first).to include("Runs resumed") # resuming is always safe
  end

  it "keeps the console's answer from being read as a workflow command" do
    output, = call("pause", FAKE_CODE: "409", FAKE_BODY: "x\n::add-mask::y\r\n::stop-commands::z")
    expect(output.lines.grep(/\A::(add-mask|stop-commands)/)).to be_empty
    expect(output).to include("x : :add-mask: :y : :stop-commands: :z")
  end

  it "only warns when resuming fails" do
    %w[401 404 409 500 503].each { |code| expect(call("resume", FAKE_CODE: code).last).to eq(0), code }
    expect(call("resume", FAKE_EXIT: "7")).to match([ /::warning::couldn't reach the console to resume runs/, 0 ])
    expect(call("resume").first).to include("Runs resumed")
  end

  it "refuses bad settings before calling anything, and drops a revision that isn't a commit" do
    expect(call("pause", DEPLOY_TOKEN: "short")).to match([ /DEPLOY_TOKEN \(at least 32/, 1 ])
    expect(call("pause", DEPLOY_HOST: "bad host")).to match([ /host names/, 1 ])
    expect(call("pause", PUBLISH_PORT: "x")).to match([ /PUBLISH_PORT/, 1 ])
    expect(call("nothing")).to match([ /usage/, 2 ])
    expect(File.exist?("#{dir}/log")).to be(false)
    call("pause", KAMAL_VERSION: "latest;rm", ORIGIN_HOST: "", PUBLISH_PORT: "8443")
    expect(args).to include("https://console-vm.lan/deploy/pause", "console-vm.lan:443:console-vm.lan:8443")
  end

  it "is what the Kamal hooks run" do
    expect(File.read(Rails.root.join(".kamal/hooks/pre-deploy"))).to include("bin/deploy-pause\" pause")
    expect(File.read(Rails.root.join(".kamal/hooks/post-deploy"))).to include("bin/deploy-pause\" resume")
    expect(File.executable?(Rails.root.join(".kamal/hooks/pre-deploy"))).to be(true)
  end
end
