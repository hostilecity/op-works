require "rails_helper"

# Restart services (MOVE-RESTARTS-SERVICES, FR-6.7) against stand-ins for git, ansible-inventory and ansible-playbook,
# which answer as services_restart.yml would, and vSphere's guest tools, stubbed. No VM is reached. Tenants of the
# spec's own; nothing here is the live inventory.
RSpec.describe Runs::ServicesRestartJob do
  let(:operator) { create(:operator) }
  let(:fake) { Pathname(Dir.mktmpdir) }
  let(:workspaces) { Pathname(Dir.mktmpdir) }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:vsphere_password) { "vsphere-#{'p' * 20}" }
  let(:guest) { instance_double(VsphereGuestinfo, ipv4: "10.27.192.3") }
  let(:host) { "web-vm.example.net" }
  let(:containers) do
    [ { "name" => "postgres", "tier" => 0, "action" => "restarted", "down_seconds" => 6.2, "resolvers" => [ "10.27.192.1" ], "getent" => "ok", "problem" => nil },
      { "name" => "web-web-1a2b", "tier" => 1, "action" => "started", "down_seconds" => 9.8, "resolvers" => [ "10.27.192.1" ], "getent" => "none", "problem" => nil },
      { "name" => "kamal-proxy", "tier" => 2, "action" => "started", "down_seconds" => 12.0, "resolvers" => [ "10.27.192.1" ], "getent" => "ok", "problem" => nil } ]
  end

  def save(provider, settings, secret) = Integration.transaction { Integration.for(provider).change!(settings:, secret:, actor: operator) }

  def calls = fake.join("calls").read.lines(chomp: true).map { JSON.parse(_1) }

  def lines(run) = run.log_lines.pluck(:text)

  def answer(report, recap: "ok=4 changed=1 unreachable=0 failed=0")
    items = report ? "ok: [#{host}] => {\n    \"msg\": #{"OP_WORKS_SERVICES_RESTART #{report.to_json}".to_json}\n}\n" : ""
    fake.join("out").write("#{items}PLAY RECAP ****\n#{host} : #{recap}\n")
  end

  def restart(tenant: "web")
    run = Runs.restart_services!(tenant:, name: "web", actor: operator)
    described_class.perform_now(run.id)
    run.reload
  end

  def connection = JSON.parse(fake.join("connection.json").read)

  before do
    Tenant.new_tenant(name: "web", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", root_written: true).save!
    infrastructure_app!("hostilecity/op-works", actor: operator)
    save("vm_access", { user: "engineer" }, ssh_key)
    save("vsphere", { server: "esxi.lan", user: "svc-console" }, vsphere_password)
    allow(VsphereGuestinfo).to receive(:new).and_return(guest)
    hostvars = { host => { "instance_tenant" => "web", "instance_name" => "web" }, "web-legacy.example.net" => { "instance_tenant" => "legacy/fleet", "instance_name" => "web" } }
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => hostvars } }.to_json)
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..] }.to_json) }' -- "$(basename "$0")" "$@")
    playbook = <<~SH
      for a; do case "$a" in @*) cp "${a#@}" "#{fake}/connection.json" ;; esac; done
      if [ "$ANSIBLE_DISPLAY_OK_HOSTS" = True ]; then cat "#{fake}/out"; else grep -v '"msg":' "#{fake}/out"; fi
    SH
    { "git" => <<~SH, "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => playbook }.each do |tool, body|
      case "$1" in
        clone) mkdir -p "$8/ansible" ;;
        rev-parse) echo "#{'a' * 40}" ;;
      esac
    SH
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    stub_const("Runs::Command::BASE_ENV", Runs::Command::BASE_ENV.merge("PATH" => "#{fake}:/usr/local/bin:/usr/bin:/bin"))
    stub_const("#{described_class}::WORKSPACES", -> { workspaces.join("runs") })
    stub_const("#{described_class}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
  end

  after { FileUtils.rm_rf([ fake, workspaces ]) }

  it "never restarts the console's own instance" do
    allow(MoveRequest).to receive(:console_vm?).and_return(true)
    run = restart
    expect(run).to have_attributes(state: "failed", failure_reason: "refused")
    expect(run.log_lines.pluck(:text).last).to include("web runs this console: nothing was restarted")
    expect(fake.join("calls")).not_to exist
  end

  it "connects at the address the guest tools report in the tenant's pool, restarts Docker and the containers, and logs each one's downtime and check" do
    answer({ "docker" => { "active" => true, "state" => "active" }, "containers" => containers })
    run = restart
    expect(run).to have_attributes(state: "succeeded", summary: "Restarted Docker and 3 long-lived containers on web: each resolves through the host's nameservers.")
    expect(calls.last["args"]).to include("services_restart.yml", "--limit", host)
    expect(calls.last["args"]).not_to include("--check")
    expect(guest).to have_received(:ipv4).with("web")
    expect(connection).to include("ansible_host" => "10.27.192.3")
    expect(connection["ansible_ssh_args"]).to end_with("-o HostKeyAlias=#{host}")
    expect(lines(run)).to include("Connecting to #{host} at 10.27.192.3, the address its guest tools report on 10.27.192.0/28, with its pinned host key.",
                                  "postgres: restarted, down 6.2 s; resolvers 10.27.192.1, getent ok",
                                  "web-web-1a2b: started, down 9.8 s; resolvers 10.27.192.1, no getent in its image",
                                  "kamal-proxy: started, down 12.0 s; resolvers 10.27.192.1, getent ok")
    expect(lines(run).join("\n")).not_to include(vsphere_password)
    expect(AuditEvent.where(target_type: "Run", target_id: run.id).pluck(:action)).to match_array(%w[run.started run.finished])

    answer({ "docker" => { "active" => true, "state" => "active" }, "containers" => [] })
    expect(restart.summary).to eq("Restarted Docker on web; it has no long-lived containers.")
  end

  it "refuses an address outside the tenant's pool, or none, and fails when vSphere can't be read, restarting nothing" do
    answer({ "docker" => { "active" => true }, "containers" => [] })
    [ "169.254.10.2", "10.27.192.20", nil ].each do |address|
      allow(guest).to receive(:ipv4).and_return(address)
      run = restart
      expect(run).to have_attributes(state: "failed", failure_reason: "refused")
      expect(lines(run).last).to eq("Failed: web's guest tools report #{address || 'no address'}, not one in tenant web's 10.27.192.0/28: nothing was restarted. " \
                                    "Try again once it has its address there")
    end
    allow(guest).to receive(:ipv4).and_raise(VsphereGuestinfo::Error, "refused with #{vsphere_password}")
    run = restart
    expect(run).to have_attributes(state: "failed", failure_reason: "error")
    expect(lines(run).last).to start_with("Failed: the worker couldn't read web's address over the vSphere API (refused with ")
    expect(lines(run).join).not_to include(vsphere_password)
    expect(calls.map { _1["tool"] }).not_to include("ansible-playbook")
  end

  it "reaches a legacy tenant's VM by its DNS name, and refuses an inventory name that isn't a host name" do
    answer({ "docker" => { "active" => true }, "containers" => [] }, recap: "ok=4 changed=1 unreachable=0 failed=0").then { fake.join("out").write(fake.join("out").read.gsub(host, "web-legacy.example.net")) }
    Tenant.legacy_row!("fleet")
    run = restart(tenant: "legacy/fleet")
    expect(run).to have_attributes(state: "succeeded")
    expect(lines(run)).to include("fleet is a legacy tenant, with no address pool: connecting to web-legacy.example.net by its DNS name.")
    expect(connection).not_to have_key("ansible_host")
    expect(connection["ansible_ssh_args"]).not_to include("HostKeyAlias")
    expect(guest).not_to have_received(:ipv4)

    fake.join("inventory.json").write({ "_meta" => { "hostvars" => { "web -oProxyCommand=x" => { "instance_tenant" => "web", "instance_name" => "web" } } } }.to_json)
    expect(lines(restart).last).to eq("Failed: the inventory's name for web (web -oProxyCommand=x) isn't a host name")
  end

  it "fails with Retry when a runner job runs, Docker doesn't come back, a container's check fails, or the play doesn't finish or report" do
    answer({ "busy" => true })
    expect(restart).to have_attributes(state: "failed", failure_reason: "refused", summary: "A runner job was still running after 30 minutes, so nothing was restarted. Try again once it ends.")

    answer({ "docker" => { "active" => false, "state" => "failed", "journal" => [ "dockerd: failed to start daemon" ] }, "containers" => containers.map { _1.slice("name", "tier").merge("action" => "not started") } })
    run = restart
    expect(run).to have_attributes(failure_reason: "check_failed",
                                   summary: "Docker on web isn't active after its restart (docker.service is failed): 3 containers stopped and none started. " \
                                            "Its last journal lines are in the log. Try again once Docker runs.")
    expect(lines(run)).to include("  journal: dockerd: failed to start daemon")
    answer({ "docker" => "nonsense" })
    expect(restart.summary).to start_with("Docker on web isn't active after its restart (docker.service is in an unknown state): 0 containers")

    bad = containers.dup
    bad[1] = bad[1].merge("problem" => "its upstream resolvers are loopback (127.0.0.1, ::1), which answer nothing")
    answer({ "docker" => { "active" => true, "state" => "active" }, "containers" => bad })
    run = restart
    expect(run).to have_attributes(failure_reason: "check_failed",
                                   summary: "Docker on web restarted, but web-web-1a2b: its upstream resolvers are loopback (127.0.0.1, ::1), which answer nothing. Try again.")
    expect(lines(run)).to include("web-web-1a2b: started, down 9.8 s; its upstream resolvers are loopback (127.0.0.1, ::1), which answer nothing")
    answer({ "docker" => { "active" => true }, "containers" => [ { "name" => "x", "action" => "gone", "problem" => "it was removed during the restart" } ] })
    expect(lines(restart)).to include("x: gone; it was removed during the restart")

    answer({ "error" => "The restart script stopped (exit 1): Traceback" })
    expect(restart).to have_attributes(failure_reason: "error", summary: "The restart script stopped (exit 1): Traceback")
    answer(nil, recap: "ok=1 changed=0 unreachable=1 failed=0")
    expect(restart).to have_attributes(failure_reason: "check_failed", summary: "The restart didn't finish: 1 unreachable, 0 failed: try again.")
    fake.join("out").write("PLAY RECAP ****\n")
    expect(restart.summary).to eq("The restart didn't finish: try again.")
    answer(nil)
    expect(lines(restart).last).to eq("Failed: The play reported nothing.")
    [ "OP_WORKS_SERVICES_RESTART {", "OP_WORKS_SERVICES_RESTART []" ].each do |message|
      fake.join("out").write("ok: [#{host}] => {\n    \"msg\": #{message.to_json}\n}\nPLAY RECAP ****\n#{host} : ok=4 changed=1 unreachable=0 failed=0\n")
      expect(lines(restart).last).to eq("Failed: The play's report isn't the shape services_restart.yml prints.")
    end
  end
end
