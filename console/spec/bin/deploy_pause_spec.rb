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
    expect(output).to include("::error::the console refused the deploy: a run is applying changes", '"job_type":"apply"')
    output, status = call("pause", FAKE_CODE: "401")
    expect([ status, output ]).to match([ 1, /refused DEPLOY_TOKEN/ ])
    expect(call("pause", FAKE_CODE: "500").last).to eq(1)
    expect(call("pause", FAKE_EXIT: "28").last).to eq(1) # a timeout is not "no console"
  end

  # A Terraform change's CI takes about a minute, so the deploy after it can meet the change's own apply (2026-12-22).
  it "waits for an apply that ends within DEPLOY_PAUSE_WAIT, then pauses, and never waits to resume" do
    File.write("#{dir}/sleep", "#!/bin/sh\necho \"$1\" >> \"#{dir}/slept\"\n[ $(wc -l < \"#{dir}/slept\") -lt 2 ] || echo 200 > \"#{dir}/code\"\n")
    File.chmod(0o755, "#{dir}/sleep")
    File.write("#{dir}/code", "409")
    File.write("#{dir}/curl", File.read("#{dir}/curl").sub("${FAKE_CODE:-200}", "$(cat #{dir}/code)"))
    output, status = call("pause", DEPLOY_PAUSE_WAIT: "1800")
    expect([ status, output ]).to match([ 0, /applying changes: asking again.*Runs paused/m ])
    expect(File.readlines("#{dir}/slept", chomp: true)).to eq(%w[60 60])

    File.write("#{dir}/code", "409")
    expect(call("resume", DEPLOY_PAUSE_WAIT: "1800").last).to eq(0)
    expect(call("pause", DEPLOY_PAUSE_WAIT: "soon")).to match([ /refused the deploy/, 1 ])
    expect(File.readlines("#{dir}/slept").size).to eq(2)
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
