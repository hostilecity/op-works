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

  before do
    Instance.create!(tenant: "web", name: "web", address: "module.web", in_git: true, in_state: true, power_state: "on", observed_at: Time.current)
    InstanceService.create!(tenant: "web", name: "web", state: "generated", services: { "docker" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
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
    expect(run).to have_attributes(state: "succeeded", summary: "3 containers restarted. Down for 12 seconds at most.")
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
    expect(restart.summary).to eq("Docker restarted. It had no containers to restart.")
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
    [ Instance, InstanceService ].each { |records| records.update_all(tenant: "legacy/fleet") }
    run = restart(tenant: "legacy/fleet")
    expect(run).to have_attributes(state: "succeeded")
    expect(lines(run)).to include("fleet is a legacy tenant, with no address pool: connecting to web-legacy.example.net by its DNS name.")
    expect(connection).not_to have_key("ansible_host")
    expect(connection["ansible_ssh_args"]).not_to include("HostKeyAlias")
    expect(guest).not_to have_received(:ipv4)

    [ Instance, InstanceService ].each { |records| records.update_all(tenant: "web") }
    fake.join("inventory.json").write({ "_meta" => { "hostvars" => { "web -oProxyCommand=x" => { "instance_tenant" => "web", "instance_name" => "web" } } } }.to_json)
    expect(lines(restart).last).to eq("Failed: the inventory's name for web (web -oProxyCommand=x) isn't a host name")
  end

  it "fails with Retry when a runner job runs, Docker doesn't come back, a container's check fails, or the play doesn't finish or report" do
    answer({ "busy" => true })
    expect(restart).to have_attributes(state: "failed", failure_reason: "refused", summary: "A GitHub job was still running after 30 minutes. Nothing was restarted.")

    answer({ "docker" => { "active" => false, "state" => "failed", "journal" => [ "dockerd: failed to start daemon" ] }, "containers" => containers.map { _1.slice("name", "tier").merge("action" => "not started") } })
    run = restart
    expect(run).to have_attributes(failure_reason: "check_failed",
                                   summary: "Docker didn't start again, so none of its containers run.")
    expect(lines(run)).to include("  journal: dockerd: failed to start daemon")
    answer({ "docker" => "nonsense" })
    expect(lines(restart)).to include("docker.service is in an unknown state.")

    bad = containers.dup
    bad[1] = bad[1].merge("problem" => "its upstream resolvers are loopback (127.0.0.1, ::1), which answer nothing")
    answer({ "docker" => { "active" => true, "state" => "active" }, "containers" => bad })
    run = restart
    expect(run).to have_attributes(failure_reason: "check_failed",
                                   summary: "web-web-1a2b restarted, but can't look up names.")
    expect(lines(run)).to include("web-web-1a2b: started, down 9.8 s; its upstream resolvers are loopback (127.0.0.1, ::1), which answer nothing")
    answer({ "docker" => { "active" => true }, "containers" => [ { "name" => "x", "action" => "gone", "problem" => "it was removed during the restart" } ] })
    expect(lines(restart)).to include("x: gone; it was removed during the restart")

    answer({ "error" => "The restart script stopped (exit 1): Traceback" })
    expect(restart).to have_attributes(failure_reason: "error", summary: "The console can't tell whether they are all back.")
    answer(nil, recap: "ok=0 changed=0 unreachable=1 failed=0")
    expect(restart).to have_attributes(failure_reason: "check_failed", summary: "web can't be reached. Nothing was restarted.")
    answer(nil, recap: "ok=1 changed=0 unreachable=1 failed=0") # it got in, and was cut off later
    expect(restart).to have_attributes(failure_reason: "check_failed", summary: "The console can't tell whether they are all back.")
    fake.join("out").write("PLAY RECAP ****\n")
    expect(restart.summary).to eq("The console can't tell whether they are all back.")
    answer(nil)
    expect(lines(restart).last).to eq("Failed: The play reported nothing.")
    [ "OP_WORKS_SERVICES_RESTART {", "OP_WORKS_SERVICES_RESTART []" ].each do |message|
      fake.join("out").write("ok: [#{host}] => {\n    \"msg\": #{message.to_json}\n}\nPLAY RECAP ****\n#{host} : ok=4 changed=1 unreachable=0 failed=0\n")
      expect(lines(restart).last).to eq("Failed: The play's report isn't the shape services_restart.yml prints.")
    end
  end

  it "restarts one container alone when it is named, and says which didn't come back" do
    answer({ "docker" => { "active" => true }, "containers" => [ containers.last ] })
    run = Runs.restart_services!(tenant: "web", name: "web", actor: operator, container: "kamal-proxy")
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "succeeded", summary: "kamal-proxy restarted. Down for 12 seconds.")
    expect(calls.last["args"]).to include({ services_restart_container: "kamal-proxy", services_restart_retry: false }.to_json)
    expect(Run.where(job_type: "docker_read", root: "web").count).to eq(1) # what it left is read next

    answer({ "docker" => { "active" => true }, "containers" => [ *containers.first(2), containers.last.merge("problem" => "docker start failed: no") ] })
    expect(restart.summary).to eq("kamal-proxy didn't start again. The other 2 did.")
    answer({ "docker" => { "active" => true }, "containers" => [], "error" => "kamal-proxy isn't there any more" })
    expect(restart).to have_attributes(failure_reason: "error", summary: "kamal-proxy isn't there any more.")
  end

  # Which stopped container a restart may start: the one that the last restart to touch it may have left down.
  describe "a Retry" do
    let(:request) { DockerRequest.new(instance: Instance.find_by!(name: "web")) }

    def one(name = "kamal-proxy")
      run = Runs.restart_services!(tenant: "web", name: "web", actor: operator, container: name)
      described_class.perform_now(run.id)
      run.reload
    end

    def down! = answer({ "docker" => { "active" => true }, "containers" => [ containers.last.merge("problem" => "it didn't start again") ] })

    def up! = answer({ "docker" => { "active" => true }, "containers" => containers })

    def retry_given = JSON.parse(calls.last["args"].find { _1.include?("services_restart_retry") })["services_restart_retry"]

    it "may start the one a restart of it left down, until it is back" do
      down!
      one
      expect(retry_given).to be(false)
      expect([ request.retries?("kamal-proxy"), request.retries?("postgres") ]).to eq([ true, false ])
      up!
      one
      expect(retry_given).to be(true)
      expect(request.retries?("kamal-proxy")).to be(false)
    end

    it "looks past restarts of another container, and those that touched nothing" do
      down!
      one
      up!
      one("postgres")
      answer(nil, recap: "ok=0 changed=0 unreachable=1 failed=0")
      one
      restart
      answer({ "busy" => true })
      restart
      answer({ "docker" => { "active" => true }, "containers" => [], "error" => "kamal-proxy was replaced by kamal-proxy.2" })
      one
      answer({ "docker" => { "active" => true }, "containers" => [], "error" => "kamal-proxy was replaced by kamal-proxy.2, which isn't running: restart that one, or deploy again" })
      one
      answer({ "docker" => { "active" => true }, "containers" => [], "error" => "kamal-proxy was replaced by kamal-proxy.2, which is paused: unpause it by hand, or deploy again" })
      one
      allow(guest).to receive(:ipv4).and_return(nil)
      one # refused before its play
      expect(request.retries?("kamal-proxy")).to be(true)
    end

    it "counts Restart all: by the names it left down, all of them with Docker, and as over once it brought them back" do
      answer({ "docker" => { "active" => true }, "containers" => containers.map { _1["name"] == "web-web-1a2b" ? _1 : _1.merge("problem" => "docker start failed: no") } })
      expect(restart.summary).to eq("postgres and kamal-proxy didn't start again. The other one did.")
      expect(%w[postgres kamal-proxy web-web-1a2b].map { request.retries?(_1) }).to eq([ true, true, false ])
      answer({ "docker" => { "active" => false }, "containers" => [] })
      restart
      expect(request.retries?("web-web-1a2b")).to be(true)
      answer({ "docker" => { "active" => true }, "containers" => [ containers.first.merge("problem" => "its resolv.conf names no upstream resolver") ] })
      restart
      expect(request.retries?("postgres")).to be(false) # it runs
      up!
      restart
      expect(request.retries?("kamal-proxy")).to be(false)
    end

    it "looks past a Restart all whose report doesn't name it" do
      down!
      one
      answer({ "docker" => { "active" => true }, "containers" => [ containers.first, containers.last.merge("name" => "kamal-proxy-2") ] })
      expect(restart.state).to eq("succeeded")
      expect(request.retries?("kamal-proxy")).to be(true)
    end

    it "says that a deploy is the way on once an app's container fails to start a second time" do
      failing = containers.map { _1["name"] == "kamal-proxy" ? _1 : _1.merge("problem" => "docker start failed: no", "kind" => _1["name"] == "postgres" ? "postgres" : "app") }
      answer({ "docker" => { "active" => true }, "containers" => failing })
      expect(restart.summary).to eq("postgres and web-web-1a2b didn't start again. The other one did.")
      expect(restart.summary).to eq("postgres and web-web-1a2b didn't start again. The other one did. Deploy again to bring back web-web-1a2b.")
      expect(%w[postgres web-web-1a2b kamal-proxy].map { request.retries?(_1) }).to eq([ true, true, false ])
    end

    it "counts one that ran past its limit, was cut off, or reported nothing as one that may have left it down" do
      up!
      fake.join("ansible-playbook").write(fake.join("ansible-playbook").read.sub(/^for a;/, "sleep 5\nfor a;"))
      stub_const("Runs::ServicesRestartJob::ANSIBLE_TIMEOUT", 1)
      expect(one).to have_attributes(state: "failed", failure_reason: "error", summary: nil)
      expect(described_class.unknown?(Run.where(job_type: "services_restart").last)).to be(true)
      expect(request.retries?("kamal-proxy")).to be(true)
      Run.where(job_type: "services_restart").last.update_columns(failure_reason: "interrupted")
      expect(request.retries?("kamal-proxy")).to be(true)
    end
  end

  describe "its turn" do
    def asked = Runs.restart_services!(tenant: "web", name: "web", actor: operator)


    it "waits, parked, while a change of the instance has its own, then goes on" do
      answer({ "docker" => { "active" => true }, "containers" => containers })
      change = instance_double(ChangeRequest, kind: "resize", instance_name: "web", renamed_from: nil)
      allow_any_instance_of(RebootBoard).to receive(:change_on).with("web").and_return(change)
      run = asked
      described_class.perform_now(run.id)
      expect(run.reload).to be_parked
      expect(calls_made).to be_empty

      allow(change).to receive(:instance_name).and_return("another")
      described_class.perform_now(run.id)
      expect(run.reload.state).to eq("succeeded")
    end

    it "is refused once it waited too long, and one that never started is ended, so that no change waits for it" do
      run = asked
      travel 16.minutes
      Runs.recover_interrupted!
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "refused", summary: "It waited too long. Nothing was changed.")
      late = asked
      travel 16.minutes
      described_class.perform_now(late.id)
      expect(late.reload).to have_attributes(state: "failed", summary: "It waited too long. Nothing was restarted.")
    end

    it "goes first when a change of the instance hasn't had its own yet, but not for another instance's or another kind" do
      change = ->(**given) { instance_double(ChangeRequest, kind: "resize", instance_name: "web", renamed_from: nil, roots: [ "web" ], **given) }
      expect(DockerRequest.at_work(change.())).to be_nil
      run = asked
      expect(DockerRequest.at_work(change.())).to eq(run)
      expect(DockerRequest.at_work(change.(kind: "rename", instance_name: "new", renamed_from: "web"))).to eq(run)
      [ { instance_name: "other" }, { kind: "services" }, { roots: [ "legacy/fleet" ] } ].each { expect(DockerRequest.at_work(change.(**_1))).to be_nil }
      run.update_columns(state: "succeeded")
      expect(DockerRequest.at_work(change.())).to be_nil
    end

    it "never on the console's own instance, whatever started it" do
      run = asked
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      described_class.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "refused", summary: "web runs this console: nothing was restarted.")
      expect(calls_made).to be_empty
    end
  end

  def calls_made = fake.join("calls").file? ? calls : []
end
