require "rails_helper"

# The Tunnel tab's read (CLOUDFLARE-TUNNEL-SERVICE, FR-6.8) against stand-ins for git, ansible-inventory and
# ansible-playbook: the play's report arrives as tunnel_read.yml's fetch leaves it, in the run's workspace, never in the
# log. No instance is reached. A tenant root of the spec's own; nothing here is the live inventory.
RSpec.describe Runs::TunnelReadJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:now) { Time.zone.parse("2026-12-17 14:03:00 UTC") }
  let(:token) { "eyJhIjoiYjEifQ.eyJzdWIiOiJ4In0.c2lnbmF0dXJl" }
  let(:report) do
    { "unit" => "LoadState=loaded\nActiveState=active\nSubState=running\nActiveEnterTimestamp=@1795432800",
      "metrics" => [ "cloudflared_tunnel_ha_connections 4", "cloudflared_tunnel_total_requests 18200", "cloudflared_tunnel_request_errors 55",
                     'cloudflared_tunnel_server_locations{connection_id="0",edge_location="ewr08"} 1', 'cloudflared_tunnel_server_locations{connection_id="1",edge_location="iad03"} 1',
                     'cloudflared_tunnel_server_locations{connection_id="2",edge_location="ewr08"} 1', 'cloudflared_tunnel_server_locations{connection_id="3",edge_location="lhr01"} 0',
                     'build_info{goversion="go1.24",revision="abc",type="",version="2026.11.1"} 1' ],
      "ready" => 200, "tunnel" => [ "tunnel: 6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10" ],
      "journal" => [ "2026-12-17T13:52:10+0000 cloudflared cloudflared[812]: 2026-12-17T13:52:10Z INF Registered tunnel connection connIndex=0 location=ewr08 protocol=quic",
                     "2026-12-17T13:58:40+0000 cloudflared cloudflared[812]: 2026-12-17T13:58:40Z ERR Origin timed out path=/hooks?key=s3cr3tvalue&x=1 originService=https://fleet-api-vm.hostilecity.net",
                     "2026-12-17T13:59:00+0000 cloudflared cloudflared[812]: 2026-12-17T13:59:00Z WRN Request failed Authorization: Bearer #{token} cookie=session=abc",
                     "-- No entries --" ] }
  end

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def answer(report, recap: "ok=8 changed=0 unreachable=0 failed=0")
    fake.join("report.json").write(report.is_a?(String) ? report : report.to_json) if report
    FileUtils.rm_f(fake.join("report.json")) unless report
    fake.join("out").write("PLAY RECAP ****\ncloudflared-vm.hostilecity.net : #{recap}\n")
  end

  def read
    run = Runs.read_tunnel!(tenant: "apps", name: "cloudflared", actor: operator)
    described_class.perform_now(run.id)
    run.reload
  end

  before do
    travel_to(now)
    new_tenant!("apps", root_written: true)
    infrastructure_app!("hostilecity/op-works", actor: operator)
    save("vm_access", { user: "engineer" }, ssh_key)
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => { "cloudflared-vm.hostilecity.net" => { "instance_tenant" => "apps", "instance_name" => "cloudflared" } } } }.to_json)
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], env: ENV.to_h }.to_json) }' -- "$(basename "$0")" "$@")
    { "git" => <<~SH, "ansible-inventory" => %(cat "#{fake}/inventory.json"),
      case "$1" in
        clone) mkdir -p "$8/ansible" ;;
        rev-parse) echo "#{'a' * 40}" ;;
      esac
    SH
      "ansible-playbook" => %(if [ -f "#{fake}/report.json" ]; then cp "#{fake}/report.json" "$OP_WORKS_TUNNEL_REPORT"; fi; cat "#{fake}/out") }.each do |tool, body|
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    stub_const("#{described_class}::WORKSPACES", -> { workspaces.join("runs") })
    stub_const("#{described_class}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
  end

  after { FileUtils.rm_rf([ fake, workspaces ]) }

  # TUNNEL-ORIGIN-CERT: what it serves may not be all that main has.
  it "keeps which routes are served, each checked, and those of the last read when the instance has no record of them" do
    good = { "hostname" => "app.example.net", "vm" => "web-1", "port" => 443, "scheme" => "https" }
    bad = [ good.merge("hostname" => "<b>"), good.merge("vm" => "../x"), good.merge("port" => "443"), good.merge("scheme" => "ftp"), "x" ]
    answer(report.merge("live" => { "routes" => [ good.merge("origin" => "x"), *bad ], "unchecked" => [ "app.example.net", "other.example.net" ], "renamed" => "x" }))
    read
    tunnel = TunnelRead.find_by!(tenant: "apps", name: "cloudflared")
    kept = { "routes" => [ good ], "unchecked" => [ "app.example.net" ], "renamed" => "", "at" => now.iso8601(6) }
    expect(tunnel.vm["live"]).to eq(kept)
    expect(tunnel.live).to eq([ good.merge("unchecked" => true) ])
    travel 5.minutes
    answer(report.merge("live" => { "routes" => nil })) # rebuilt, and nothing installed yet
    read
    expect(tunnel.reload.vm["live"]).to eq(kept)
    answer(report.merge("live" => { "routes" => Array.new(501) { good.merge("hostname" => "n#{_1}.example.net") } })) # no tunnel of the console's has so many
    read
    expect(tunnel.reload.vm["live"]).to eq(kept)
    expect(tunnel.live_now).to be_present
    Run.create!(job_type: "service_apply", parameters: {}, root: "apps", state: "succeeded", finished_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
    expect(tunnel.live_now).to be_nil
  end

  it "keeps what the instance said, the journal redacted, and none of it in the run's log" do
    answer(report)
    run = read
    expect(run).to have_attributes(state: "succeeded", summary: "Online: 4 of 4 connections, cloudflared 2026.11.1.")
    playbook = calls.find { _1["tool"] == "ansible-playbook" }
    expect(playbook["args"]).to include("tunnel_read.yml", "--limit", "cloudflared-vm.hostilecity.net")
    expect(playbook["env"]["OP_WORKS_TUNNEL_REPORT"]).to end_with("/tunnel-report.json")
    tunnel = TunnelRead.find_by!(tenant: "apps", name: "cloudflared")
    expect(tunnel).to have_attributes(state: "online", run:, read_at: now)
    expect(tunnel.vm.except("journal")).to eq("active_state" => "active", "sub_state" => "running", "load_state" => "loaded", "active_since" => "2026-11-23T11:20:00Z", "ready" => true,
                                              "connections" => 4, "requests" => 18_200, "errors" => 55, "locations" => %w[ewr08 iad03], "version" => "2026.11.1",
                                              "tunnel_id" => "6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10", "protocol" => "quic")
    expect(tunnel.vm["journal"]).to eq([
      { "time" => "13:52:10", "level" => "INF", "text" => "Registered tunnel connection connIndex=0 location=ewr08 protocol=quic" },
      { "time" => "13:58:40", "level" => "ERR", "text" => "Origin timed out path=/hooks?key=[redacted]&x=[redacted] originService=https://fleet-api-vm.hostilecity.net" },
      { "time" => "13:59:00", "level" => "WRN", "text" => "Request failed Authorization: [redacted] cookie=[redacted]" },
      { "time" => nil, "level" => nil, "text" => "-- No entries --" }
    ])
    expect(tunnel.samples).to eq([ [ now.iso8601, 18_200, 55 ] ])
    expect(run.log_lines.pluck(:text).join("\n")).not_to include("s3cr3tvalue", token, "Registered tunnel")
    expect(workspaces.join("runs").children).to be_empty
  end

  it "says degraded with fewer connections, offline when it isn't running, and keeps the last read when unreachable or failed" do
    answer(report.merge("metrics" => [ "cloudflared_tunnel_ha_connections 2" ], "journal" => []))
    expect(read.summary).to eq("Degraded: 2 of 4 connections.")
    answer(report.merge("unit" => "LoadState=loaded\nActiveState=failed\nSubState=failed", "metrics" => []))
    expect(read.summary).to eq("Offline: 0 of 4 connections.")
    tunnel = TunnelRead.find_by!(name: "cloudflared")
    expect(tunnel.vm).to include("active_state" => "failed", "connections" => nil, "version" => nil, "active_since" => nil)

    answer(nil, recap: "ok=0 changed=0 unreachable=1 failed=0")
    run = read
    expect(run).to have_attributes(state: "failed", failure_reason: "check_failed")
    expect(tunnel.reload).to have_attributes(state: "unreachable", run:)
    expect(tunnel.vm["active_state"]).to eq("failed") # kept
    answer(nil, recap: "ok=3 changed=0 unreachable=0 failed=1")
    expect(read.log_lines.pluck(:text)).to include("Failed: The tunnel read didn't finish: 1 failed.")
    expect(tunnel.reload.state).to eq("failed")
  end

  it "fails a run whose play fetched no report, or one that isn't the play's shape" do
    answer(nil)
    expect(read.log_lines.pluck(:text)).to include("Failed: The play fetched no report.")
    [ "{", [ 1 ].to_json, { "unit" => 1, "metrics" => [] }.to_json ].each do |text|
      answer(text)
      expect(read.log_lines.pluck(:text)).to include("Failed: The play's report isn't the shape tunnel_read.yml writes."), text
    end
    expect(TunnelRead.find_by!(name: "cloudflared").state).to eq("failed")
  end

  it "stops quietly when the run is ended under it" do
    answer(report)
    allow(TunnelRead).to receive(:record!).and_raise(Runs::Ended)
    run = Runs.read_tunnel!(tenant: "apps", name: "cloudflared", actor: operator)
    expect { described_class.perform_now(run.id) }.not_to raise_error
    expect(TunnelRead.count).to eq(0)
  end

  it "redacts query values, authorization and cookie values and token-shaped strings, keeping a UUID" do
    expect(described_class.redact("GET /a?token=abc&b=2 Authorization: Basic dXNlcjpwYXNz x-api-key=k1 6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10 #{'Z' * 40}"))
      .to eq("GET /a?token=[redacted]&b=[redacted] Authorization: [redacted] x-api-key=[redacted] 6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10 [redacted]")
  end

  describe TunnelReadsJob do
    it "reads each current instance with the tunnel on main, once, and nothing without VM access or GitHub" do
      Instance.create!(tenant: "apps", name: "cloudflared", address: "module.cloudflared", in_git: true, in_state: true)
      [ [ "cloudflared", { ServiceCatalog::TUNNEL => { "tunnel_name" => "apps" } } ], [ "gone", { ServiceCatalog::TUNNEL => { "tunnel_name" => "apps" } } ], [ "web", { "docker" => {} } ] ].each do |name, services|
        InstanceService.create!(tenant: "apps", name:, state: "generated", services:, commit_sha: "a" * 40, synced_at: now)
      end
      expect { described_class.perform_now }.to change { Run.where(job_type: "tunnel_read").count }.by(1)
      expect(Run.where(job_type: "tunnel_read").sole).to have_attributes(parameters: { "tenant" => "apps", "instance" => "cloudflared" }, started_by_type: "system")
      expect { described_class.perform_now }.not_to(change { Run.count }) # one already queued
      Integration.for("github_app").destroy!
      Run.update_all(state: "succeeded")
      expect { described_class.perform_now }.not_to(change { Run.count })
    end
  end

  # INSTANCE-MAINTENANCE: the instance's own account of who is in maintenance, which settles what a switch left open.
  it "keeps who is in maintenance and what holds, taking nothing else from the report, and settles an unsure switch by it" do
    tunnel = Instance.create!(tenant: "apps", name: "cloudflared", address: "module.cloudflared", in_git: true, in_state: true)
    web = Instance.create!(tenant: "apps", name: "web-1", address: "module.web-1", in_git: true, in_state: true)
    switch = Run.create!(job_type: "maintenance", root: "apps", state: "failed", failure_reason: "interrupted", finished_at: 1.minute.ago, maintenance: { "press" => "p", "began" => true },
                         parameters: { "tenant" => "apps", "instance" => "cloudflared", "app" => "web-1", "turn" => "on" }, **Run.starter_columns(operator))
    answer(report.merge("maintenance" => { "file" => "there", "names" => [ "web-1", "No Name", 7 ], "renamed" => "2026-12-17T13:00:00.123456Z", "matches" => true, "loaded" => true, "ready" => true, "page" => "yes",
                                                  "answers" => { "web-1" => "a" * 64, "web-2" => "b" * 64 }, "wrong" => [ "web-1", "web-2" ], "routes" => [ "secret" ] }))
    read
    found = TunnelRead.for(tunnel).vm["maintenance"]
    expect(found).to eq("file" => "there", "names" => [ "web-1" ], "answers" => { "web-1" => "a" * 64 }, "wrong" => [ "web-1" ], "renamed" => "2026-12-17T13:00:00.123456Z", "at" => now.utc.iso8601(6), "matches" => true, "loaded" => true, "ready" => true, "page" => false)
    expect(MaintenanceSwitch.new(switch.reload).outcome).to eq("switched")
    answer(report.merge("maintenance" => { "file" => "there", "names" => [ "web-1" ], "answers" => { "web-1" => "<b>" }, "wrong" => nil, "renamed" => "<b>yesterday</b>" }))
    read
    expect(TunnelRead.for(tunnel).vm["maintenance"]).to include("renamed" => "", "answers" => {}, "wrong" => [])
    expect(Maintenance.sole).to have_attributes(instance: web, on: true, tunnels: [ tunnel.id ])
  end
end
