require "rails_helper"
require "rake"

# The console's own move by hand (CONSOLE-MOVE-RUNBOOK, docs/runbooks/move-console-to-tenant.md): its files written by
# the console's own generator into a checkout of main, as a move's propose run writes them, and its records moved to
# its new tenant afterwards, as a move's step 5 does.
RSpec.describe "tenants:move_files and tenants:move_records" do
  include MovePlans

  before(:all) { Rails.application.load_tasks if Rake::Task.tasks.none? { _1.name == "tenants:move_files" } }

  let(:root) { Pathname(Dir.mktmpdir) }
  let(:source_files) { %w[tf-config/projects/platform/instance_console.tf tf-config/projects/platform/instance_console.services.yml] }
  let!(:platform) { new_tenant!("platform", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", interface_identifier: "opt9", root_written: true) }
  let(:services_text) { Generated::Header.wrap("docker: {}\npostgres:\n  app_user: console\n") }
  let(:values) do
    { "name" => "console", "network" => "protected", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 60, "disk_label" => "Hard disk 1", "guest_id" => "debian11_64Guest",
      "dns_zone" => "hostilecity.net", "fleet_agent" => true }
  end
  let!(:console) do
    Instance.create!(tenant: "legacy/platform", name: "console", address: "module.console", in_git: true, in_state: true, network: "protected", power_state: "on",
                     ipv4: "10.27.0.20", dns_name: "console-vm.hostilecity.net", disk_count: 1, file_values: values, observed_at: Time.current, protected: true)
  end

  before do
    # As the console wrote them, not main's own: those go when the console has moved, and this must still pass then.
    console_vm_in!
    root.join("tf-config/projects/platform").mkpath
    root.join(source_files.first).write(Generated::InstanceFile.new(tenant: "legacy/platform", **values.symbolize_keys).content)
    root.join(source_files.last).write(services_text)
    root.join("tf-config/tenants/platform").mkpath
    root.join("tf-config/projects/network").mkpath
    InstanceService.create!(tenant: "legacy/platform", name: "console", state: "generated", services: { "postgres" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
  end

  after { FileUtils.rm_rf(root) }

  def run(task, env = {})
    saved = env.keys.index_with { ENV.fetch(_1, nil) }
    env.each { ENV[_1] = _2 }
    output = StringIO.new
    stdout, $stdout = $stdout, output
    Rake::Task[task].tap(&:reenable).invoke(*args)
    output.string
  ensure
    $stdout = stdout
    saved&.each { ENV[_1] = _2 }
  end

  let(:args) { %w[console platform] }

  def files! = run("tenants:move_files", "ROOT" => root.to_s, "RECORD_ID" => MovePlans::RECORD_ID)

  def refused(message, task = "tenants:move_files", env = { "ROOT" => root.to_s, "RECORD_ID" => MovePlans::RECORD_ID })
    expect { run(task, env) }.to raise_error(SystemExit).and output(message).to_stderr
  end

  describe "tenants:move_files" do
    it "writes the files a move of the console would: the one shape with Hard disk 1 and its zone, the import, its services, the removed block" do
      expect(files!.lines.map(&:chomp)).to eq([ "Created tf-config/tenants/platform/instance_console.tf", "Created tf-config/tenants/platform/import_console.tf",
                                                "Created tf-config/tenants/platform/instance_console.services.yml", "Deleted tf-config/projects/platform/instance_console.tf",
                                                "Deleted tf-config/projects/platform/instance_console.services.yml", "Created tf-config/projects/platform/removed_console.tf" ])
      form = MoveRequest.new(instance: console, target: "platform", by_hand: true)
      instance = root.join("tf-config/tenants/platform/instance_console.tf").read
      expect(instance).to eq(Generated::InstanceFile.new(tenant: "platform", **form.target_values.symbolize_keys).content)
      expect(instance).to include(%(disk_label  = "Hard disk 1"), %(dns_zone    = "hostilecity.net"), "network_id  = module.placement.tenant_network_id")
      expect(instance).not_to include("ovf_path", "cloud_init")
      expect(root.join("tf-config/tenants/platform/import_console.tf").read).to eq(
        Generated::MoveFiles::ImportFile.new(tenant: "platform", name: "console", record_id: MovePlans::RECORD_ID).content
      )
      expect(root.join("tf-config/tenants/platform/import_console.tf").read).to include(%(id = "/ha-datacenter/vm/console"), %(id = "#{MovePlans::RECORD_ID}"))
      expect(root.join("tf-config/tenants/platform/instance_console.services.yml").read).to eq(services_text)
      expect(root.join("tf-config/projects/platform/removed_console.tf").read).to include("from = module.console", "destroy = false")
      source_files.each { expect(root.join(_1)).not_to exist }
      expect(root.join("tf-config/projects/network").children).to be_empty # no access file: nothing to carry
    end

    it "rewrites its access file as the target tenant's, as the move would" do
      state = { "network" => "protected", "host" => "console-vm.hostilecity.net", "exposures" => { "preseed" => { "ports" => "8800", "protocol" => "TCP" } }, "grants" => [],
                "egress" => [ { "id" => "e000001", "alias" => "smtp_relay", "ports" => "587", "protocol" => "TCP" } ] }
      ChangeRequest.create!(root: "network", title: "console's access", kind: "access", state: "applied", merge_sha: "d" * 40, merged_at: 1.day.ago,
                            **ChangeRequest.requested_by(create(:operator)), files: [ { "access" => { "name" => "console", "state" => state } } ])
      path = root.join(Generated::AccessFile.path_for("console"))
      path.write(Generated::AccessFile.new(name: "console", state:).content)
      expect(files!).to include("Updated tf-config/projects/network/access_console.tf")
      after = MoveRequest.new(instance: console, target: "platform", by_hand: true).access_after
      expect(after).to include("network" => "tenant", "tenant" => "platform")
      expect(path.read).to eq(Generated::AccessFile.new(name: "console", state: after).content)
    end

    it "writes nothing when the move would be refused, the record ID is wrong, or ROOT isn't main's checkout" do
      args.replace(%w[lb platform])
      refused(/Refused: lb isn't the console's own VM \(console_vm is console\): every other VM moves from its Settings tab/)
      args.replace(%w[console fleet])
      refused(/Refused: console can't move into fleet: there's no such tenant\./)
      args.replace(%w[console platform])
      console.update!(power_state: "off")
      refused(/Refused: console is powered off/)
      console.update!(power_state: "on")
      refused(/Refused: record_id must be <zone id>\/<record id>/, "tenants:move_files", { "ROOT" => root.to_s, "RECORD_ID" => "nope" })
      root.join(source_files.last).write("edited\n")
      refused(/Refused: pass ROOT=<a checkout of main>: the console's image has none/, "tenants:move_files", { "ROOT" => "", "RECORD_ID" => MovePlans::RECORD_ID })
      refused(/Refused: tf-config\/projects\/platform\/instance_console.services.yml isn't on main as the console wrote it/)
      root.join(source_files.first).delete
      refused(/Refused: #{root} has no tf-config\/projects\/platform\/instance_console.tf: pass ROOT=<a checkout of main>/)
      expect(root.join("tf-config/tenants/platform").children).to be_empty
    end

    it "refuses a file it didn't write" do
      root.join("tf-config/tenants/platform/import_console.tf").write("# by hand\n")
      refused(/Refused: tf-config\/tenants\/platform\/import_console.tf wasn't generated by the console/)
    end

    it "refuses a console that isn't in its records" do
      console.update!(removed_at: Time.current)
      refused(/Refused: No instance console in platform \(Legacy\): refresh first/)
    end
  end

  describe "tenants:move_records and tenants:move_records_back" do
    let(:operator) { create(:operator) }
    let(:access_before) do
      { "network" => "protected", "host" => "console-vm.hostilecity.net", "exposures" => {}, "grants" => [],
        "egress" => [ { "id" => "e000001", "alias" => "smtp_relay", "ports" => "587", "protocol" => "TCP" } ] }
    end

    before { DeployPause.pause!(revision: "console-move") }

    it "moves its row, services, backup policy and history to the target, audited, once, and proposes its tidy change" do
      PostgresRead.create!(tenant: "legacy/platform", name: "console", read_at: Time.current, data: {})
      output = run("tenants:move_records")
      tidy = ChangeRequest.find_by!(kind: "tidy")
      expect(output).to eq("console's instance, services, backup policy and history, service checks, sizes and PostgreSQL reads are tenant platform's.\n" \
                           "Change ##{tidy.id} deletes import_console.tf and removed_console.tf: its plans run once the worker is back.\n")
      expect([ tidy.root, tidy.source_root, tidy.move_change_request, tidy.paths, tidy.requested_by_label ]).to eq(
        [ "platform", "legacy/platform", nil, %w[tf-config/tenants/platform/import_console.tf tf-config/projects/platform/removed_console.tf], "system" ]
      )
      expect(Run.where(job_type: "propose").sole.parameters).to include("change_request" => tidy.id)
      expect(ChangeRequest.pending_tidy_for("console")).to eq(tidy)
      expect(Runs::ProposeJob.new.send(:move_body, tidy)).to eq("Deletes the console's move by hand's (CONSOLE-MOVE-RUNBOOK) import and removed files (TENANT-MOVE). Both plans show no changes.\n\n")
      expect(console.reload.tenant).to eq("platform")
      expect(console.instance_file).to eq("tf-config/tenants/platform/instance_console.tf")
      expect(InstanceService.where(name: "console").pluck(:tenant)).to eq([ "platform" ])
      expect(PostgresRead.where(name: "console").pluck(:tenant)).to eq([ "platform" ])
      expect(ChangeRequest.where(kind: "access")).to be_empty # no access file: nothing to record
      event = AuditEvent.where(action: Audit::Actions::MOVE_RECORDED_BY_HAND).sole
      expect([ event.actor_label, event.target_label, event.changeset ]).to eq([ "system", "console in platform", { "from" => "legacy/platform", "to" => "platform" } ])
      refused(/Refused: console is already in tenant platform's records/, "tenants:move_records", {})

      # Until console.yml's console_vm names platform, the console is still the console: its move is refused.
      expect(MoveRequest.console_vm?(console)).to be(true)
      expect(MoveRequest.new(instance: console).refusal).to start_with("console runs the console's worker")
      expect(MoveRequest.new(instance: Instance.new(tenant: "platform", name: "console")).console_vm?).to be(false)
      lb = Instance.create!(tenant: "platform", name: "lb", address: "module.lb", in_git: true, in_state: true, observed_at: Time.current)
      expect(MoveRequest.console_vm?(lb)).to be(false)
    end

    it "records its access file as the move wrote it, with the operator and merge commit given, and moves it all back for a rollback" do
      ChangeRequest.create!(root: "network", title: "console's access", kind: "access", state: "applied", merge_sha: "d" * 40, merged_at: 1.day.ago,
                            **ChangeRequest.requested_by(operator), files: [ { "access" => { "name" => "console", "state" => access_before } } ])
      after = MoveRequest.new(instance: console, target: "platform", by_hand: true).access_after
      PostgresRead.create!(tenant: "legacy/platform", name: "console", read_at: Time.current, data: {})
      console.update_columns(fleet_host_id: 7, fleet_liveness: "online", fleet_read_at: Time.current) # a host the row holds goes with it, both ways
      run("tenants:move_records", "ACTOR" => operator.email.upcase, "MERGE_SHA" => "e" * 40)
      expect(PostgresRead.where(name: "console").pluck(:tenant)).to eq([ "platform" ])
      expect(console.reload).to have_attributes(tenant: "platform", fleet_host_id: 7, fleet_liveness: "online")
      recorded = ChangeRequest.where(kind: "access").order(:id).last
      expect(recorded).to have_attributes(state: "applied", merge_sha: "e" * 40, root: "network", requested_by_label: operator.email,
                                          title: "console's access after its move by hand (CONSOLE-MOVE-RUNBOOK)")
      expect(ChangeRequest.access_state(console.reload)).to eq(after)
      expect(after).to include("network" => "tenant", "tenant" => "platform", "egress" => access_before["egress"])
      expect(TenantDeletion.new(tenant: platform).send(:naming)).to eq([ "console" ])
      event = AuditEvent.where(action: Audit::Actions::MOVE_RECORDED_BY_HAND).sole
      expect([ event.actor_label, event.changeset ]).to eq([ operator.email, { "from" => "legacy/platform", "to" => "platform", "access_change" => recorded.id } ])

      # A rollback: refused while the tidy change is open, then back, the access file as it was before.
      tidy = ChangeRequest.find_by!(kind: "tidy")
      refused(/Refused: The tidy change ##{tidy.id} is still open: reject it on its page first/, "tenants:move_records_back", {})
      tidy.update!(state: "rejected")
      expect(run("tenants:move_records_back", "ACTOR" => operator.email)).to eq("console's instance, services, backup policy and history, service checks, sizes and PostgreSQL reads are platform (Legacy)'s again.\n")
      expect(console.reload.tenant).to eq("legacy/platform")
      expect(InstanceService.where(name: "console").pluck(:tenant)).to eq([ "legacy/platform" ])
      expect(PostgresRead.where(name: "console").pluck(:tenant)).to eq([ "legacy/platform" ])
      expect(console.reload).to have_attributes(fleet_host_id: 7, fleet_liveness: "online")
      expect(ChangeRequest.access_state(console)).to eq(access_before)
      expect(ChangeRequest.where(kind: "access").order(:id).last.title).to eq("console's access back as before its move by hand (CONSOLE-MOVE-RUNBOOK)")
      expect(AuditEvent.where(action: Audit::Actions::MOVE_RECORDED_BY_HAND).order(:id).last.changeset).to eq("from" => "platform", "to" => "legacy/platform")
      refused(/Refused: No instance console in tenant platform's records: nothing to move back/, "tenants:move_records_back", {})
    end

    it "proposes the tidy change again, once console_vm names the target, from the tenant the move came from" do
      tidy = ConsoleMove.new(name: "console", target: "platform").record!
      expect { ConsoleMove.new(name: "console", target: "platform").propose_tidy! }.to raise_error(ConsoleMove::Refused, "The tidy change ##{tidy.id} is still open")
      expect(MoveRequest.new(instance: console.reload, by_hand: true).refusal).to eq("The tidy change of the console's move by hand (##{tidy.id}) is still open: apply it first.")
      tidy.update!(state: "rejected")
      allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(console_vm: { tenant: "platform", name: "console" }))
      again = ConsoleMove.new(name: "console", target: "platform").propose_tidy!
      expect([ again.root, again.source_root, again.paths ]).to eq([ "platform", "legacy/platform", tidy.paths ])
      expect(MoveRequest.new(instance: console.reload).refusal).to start_with("console runs the console's worker")
    end

    it "refuses unless runs are paused, an unknown operator, a bad merge commit, and a target that isn't a ready new tenant" do
      DeployPause.resume!
      refused(/Refused: Runs aren't paused: pause them as the runbook's step 5 does, so no plan sees console half-moved/, "tenants:move_records", {})
      refused(/Refused: Runs aren't paused/, "tenants:move_records_back", {})
      DeployPause.pause!(revision: "console-move")
      refused(/Refused: No operator nobody@example.com: pass ACTOR=<an operator's email>, or none/, "tenants:move_records", { "ACTOR" => "nobody@example.com" })
      refused(/Refused: No operator nobody@example.com/, "tenants:move_records_back", { "ACTOR" => "nobody@example.com" })
      refused(/Refused: MERGE_SHA must be the hand pull request's 40-character merge commit/, "tenants:move_records", { "MERGE_SHA" => "abc" })
      platform.update!(state: "awaiting_assignment")
      refused(/Refused: platform isn't a ready new tenant/, "tenants:move_records", {})
      args.replace(%w[console legacy/fleet])
      refused(/Refused: legacy\/fleet isn't a ready new tenant/, "tenants:move_records", {})
      expect(console.reload.tenant).to eq("legacy/platform")
    end
  end
end
