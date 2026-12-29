require "rails_helper"

# A move across Terraform states (TENANT-MOVE, ADR 0023 point 5), end to end with stand-ins for git, Terraform, GitHub
# and vSphere: sandbox, created by the console in legacy shadetree's root, moves into new tenant ci. Proposed (its
# record's ID read from the source's state, its services file carried), approved once over three plans, merged with the
# three roots held, then run in five steps; each step's failure is resumed; a failed step 1 is reverted, or abandoned
# and then reverted; and once done its tidy change deletes the import and removed files.
RSpec.describe "Move jobs" do
  include_context "terraform stand-ins"

  let(:merge_sha) { "c" * 40 }
  let(:opnsense_key) { "k" * 20 }
  let(:opnsense_secret) { "s" * 40 }
  let!(:ci) { new_tenant!("ci", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", interface_identifier: "opt9", root_written: true) }
  let(:values) do
    { "name" => "sandbox", "network" => "protected", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net",
      "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/debian13.ova", "fleet_agent" => false }
  end
  let(:egress) { [ { "id" => "e000001", "alias" => "github", "ports" => "443", "protocol" => "TCP" }, { "id" => "e000002", "alias" => "smtp_relay", "ports" => "587", "protocol" => "TCP" } ] }
  let(:access) { { "network" => "protected", "host" => "sandbox-vm.example.net", "exposures" => {}, "grants" => [], "egress" => egress } }
  let!(:sandbox) do
    Instance.create!(tenant: "legacy/shadetree", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, ipv4: "10.28.0.22", dns_name: "sandbox-vm.example.net",
                     network: "protected", power_state: "on", file_values: values, observed_at: Time.current, disk_label: "disk0", disk_count: 1, guest_grows_disk: true)
  end
  let(:services) { Generated::Header.wrap("postgres:\n  app_databases:\n  - sandbox\n") }
  let(:guest) { instance_double(VsphereGuestinfo, reboot: true, dhcp: true) }
  let(:source_state) do
    { "version" => 4, "resources" => [
      { "module" => "module.sandbox", "mode" => "managed", "type" => "vsphere_virtual_machine", "name" => "this", "instances" => [ { "attributes" => { "id" => "4210-uuid" } } ] },
      { "module" => "module.sandbox", "mode" => "data", "type" => "cloudflare_zone", "name" => "this", "instances" => [ { "index_key" => 0, "attributes" => { "id" => "z" } } ] },
      { "module" => "module.sandbox", "mode" => "managed", "type" => "cloudflare_record", "name" => "this",
        "instances" => [ { "index_key" => 0, "attributes" => { "zone_id" => MovePlans::RECORD_ID.split("/").first, "id" => MovePlans::RECORD_ID.split("/").last } } ] }
    ] }
  end

  def access_change!(name, state, merged_at: 1.day.ago)
    ChangeRequest.create!(root: "network", title: "#{name}'s access", kind: "access", state: "applied", merge_sha: "d" * 40, merged_at:, **ChangeRequest.requested_by(operator),
                          files: [ { "access" => { "name" => name, "state" => state } } ])
  end

  def plans(target: move_target_plan, source: move_source_plan, network: move_network_plan(dropped: [ "e000002" ]))
    { "ci" => target, "shadetree" => source, "network" => network }.each { |root, json| fake.join("plan_#{root}.json").write(json.to_json) }
  end

  # terraform show's nth answer in a root, before its plan_<root>.json.
  def show(root, nth, json) = fake.join("show_#{root}_#{nth}.json").write(json.to_json)

  def shows_reset = Dir.glob(fake.join("shows_*")).each { File.delete(_1) }

  def target_holds(*addresses) = fake.join("list_ci").write(addresses.map { "#{_1}\n" }.join)

  # Main as the merge leaves it: the change's files written and deleted.
  def on_main(change)
    change.reload.file_operations.each do |operation, file|
      path = fake.join("files", operation == :write ? file.path : file)
      next FileUtils.rm_f(path) if operation == :delete

      FileUtils.mkdir_p(path.dirname)
      path.write(file.content)
    end
  end

  def check_runs(change, *answers) = stub_ci(*(answers.presence || [ ci_passed ]), branch: change.branch)

  def propose(change)
    Runs::ProposeJob.perform_now(Run.where(job_type: "propose").where("parameters->>'change_request' = ?", change.id.to_s).order(:id).last.id)
    change.reload
  end

  def proposed = propose(MoveRequest.new(instance: sandbox, target: "ci").submit!(actor: operator))

  # Approved and run: the merge, then the steps, as far as they go.
  def approved(change = proposed)
    check_runs(change)
    on_main(change)
    answer("head", merge_sha)
    change.approve!(actor: operator, plan_hash: change.plan_hash)
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    change.reload
  end

  def resume(change)
    shows_reset
    expect(change.resume!(actor: operator)).to be(true)
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    change.reload
  end

  # Approves and applies a tidy change or a revert, whose plans show no changes.
  def apply_follow_up(change)
    check_runs(change)
    on_main(change)
    answer("parent", change.base_sha)
    answer("head", "e" * 40)
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
      .to_return(status: 200, body: { merged: true, sha: "e" * 40 }.to_json, headers: { "Content-Type" => "application/json" })
    expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
    Runs::ApplyJob.perform_now(change.reload.apply_run_id)
    change.reload
  end

  before do
    Integration.transaction { Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: { "key" => opnsense_key, "secret" => opnsense_secret }, actor: operator) }
    stub_const("Runs::AbandonJob::WORKSPACES", -> { workspaces })
    stub_const("Runs::AbandonJob::PLUGIN_CACHE", -> { workspaces.join("plugins") })
    fake.join("terraform").write(fake.join("terraform").read
      .sub(%{show) cat "#{fake}/plan.json" ;;}, <<~SH.chomp)
        show) b=$(basename "$PWD"); n=$(( $(cat "#{fake}/shows_$b" 2>/dev/null || echo 0) + 1 )); echo "$n" > "#{fake}/shows_$b"
              if [ -f "#{fake}/show_${b}_$n.json" ]; then cat "#{fake}/show_${b}_$n.json"; elif [ -f "#{fake}/plan_$b.json" ]; then cat "#{fake}/plan_$b.json"; else cat "#{fake}/plan.json"; fi ;;
      SH
      .sub(%{apply) [ -f "#{fake}/apply_fails" ] && exit 1;}, %{apply) [ -f "#{fake}/apply_fails_$(basename "$PWD")" ] && exit 1;})
      .sub(%{state) if [ -f "#{fake}/state.json" ]; then cat "#{fake}/state.json"; fi ;;}, <<~SH.chomp))
        state) f="#{fake}/list_$(basename "$PWD")"
               case "$2" in
                 pull) [ ! -f "#{fake}/state_$(basename "$PWD").json" ] || cat "#{fake}/state_$(basename "$PWD").json" ;;
                 list) [ ! -f "$f" ] || cat "$f" ;;
                 rm) shift 3; for a; do grep -vxF -- "$a" "$f" > "$f.new"; mv "$f.new" "$f"; done ;;
               esac ;;
      SH
    log = "  log) [ ! -f \"#{fake}/log_out\" ] || cat \"#{fake}/log_out\" ;;\n"
    fake.join("git").write(fake.join("git").read.sub("  push)", "#{log}  push)"))
    fake.join("state_shadetree.json").write(source_state.to_json)
    files = fake.join("files/tf-config")
    FileUtils.mkdir_p([ files.join("projects/shadetree"), files.join("projects/network"), files.join("tenants/ci") ])
    files.join("projects/shadetree/instance_sandbox.tf").write(Generated::InstanceFile.new(tenant: "legacy/shadetree", **values.symbolize_keys).content)
    files.join("projects/shadetree/instance_sandbox.services.yml").write(services)
    files.join("projects/network/access_sandbox.tf").write(Generated::AccessFile.new(name: "sandbox", state: access).content)
    files.join("tenants/ci/backend.tf").write("terraform {}\n")
    access_change!("sandbox", access)
    runner = Instance.create!(tenant: "ci", name: "runner", address: "module.runner", in_git: true, in_state: true, network: "tenant", power_state: "on", observed_at: Time.current,
                              dns_name: "runner-vm.example.net")
    access_change!(runner.name, access.merge("host" => "runner-vm.example.net", "network" => "tenant", "tenant" => "ci", "egress" => [ egress.last.merge("id" => "e00000a") ]))
    InstanceService.create!(tenant: "legacy/shadetree", name: "sandbox", state: "generated", services: { "postgres" => {} }, commit_sha: main_sha, synced_at: Time.current)
    SizeSample.create!(tenant: "legacy/shadetree", name: "sandbox", kind: "filesystem", subject: "/", bytes: 1, capacity: 2, taken_at: Time.current)
    PostgresRead.create!(tenant: "legacy/shadetree", name: "sandbox", read_at: Time.current, data: {})
    plans
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
      .to_return(status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" })
    allow(VsphereGuestinfo).to receive(:new).and_return(guest)
    allow(guest).to receive(:ipv4).and_return("10.28.0.22", "10.27.192.1", "10.27.192.3") # the gateway's address is never the VM's
    allow_any_instance_of(Runs::ApplyJob).to receive(:pause)
  end

  describe "proposing" do
    it "reads the record's ID from the source's state, carries the services file, and plans the three roots, each with its own credentials" do
      change = proposed
      expect(change).to have_attributes(kind: "move", state: "waiting_for_approval", root: "ci", source_root: "legacy/shadetree", roots: %w[ci legacy/shadetree network],
                                        title: "Move sandbox into tenant ci", instance_name: "sandbox", target_path: "tf-config/tenants/ci/instance_sandbox.tf")
      expect(change.paths).to eq([ "tf-config/tenants/ci/instance_sandbox.tf", "tf-config/tenants/ci/import_sandbox.tf", "tf-config/tenants/ci/instance_sandbox.services.yml",
                                   "tf-config/projects/shadetree/instance_sandbox.tf", "tf-config/projects/shadetree/instance_sandbox.services.yml",
                                   "tf-config/projects/shadetree/removed_sandbox.tf", "tf-config/projects/network/access_sandbox.tf" ])
      expect(tool_calls("git", "add").sole["args"].drop(2)).to eq(change.paths)
      written = change.file_operations.to_h { |operation, file| [ operation == :write ? file.path : file, operation == :write ? file.content : nil ] }
      expect(written["tf-config/tenants/ci/instance_sandbox.tf"]).to include(%(disk_label  = "Hard disk 1"), "network_id  = module.placement.tenant_network_id")
      expect(written["tf-config/tenants/ci/instance_sandbox.tf"]).not_to include("ovf_path", "cloud_init", "guestinfo")
      expect(written["tf-config/tenants/ci/import_sandbox.tf"]).to include(%(import {\n  to = module.sandbox.vsphere_virtual_machine.this\n  id = "/ha-datacenter/vm/sandbox"\n}),
                                                                           %(import {\n  to = module.sandbox.cloudflare_record.this[0]\n  id = "#{MovePlans::RECORD_ID}"\n}))
      expect(written["tf-config/tenants/ci/instance_sandbox.services.yml"]).to eq(services)
      expect(written["tf-config/projects/shadetree/removed_sandbox.tf"]).to include("removed {\n  from = module.sandbox\n\n  lifecycle {\n    destroy = false\n  }\n}")
      expect(change.files.last.dig("access", "state")).to include("network" => "tenant", "tenant" => "ci", "egress" => [ egress.first ]) # smtp_relay is ci's already
      expect(change.move_restore).to eq("source" => values, "access" => access)
      expect(change.plan_run.summary).to eq("ci: 2 to import, 0 to add, 2 to change, 0 to destroy. legacy/shadetree: 0 to add, 0 to change, 0 to destroy, 2 to forget. " \
                                            "network: 0 to add, 1 to change, 1 to destroy.")
      state = tool_calls("terraform", "state").sole
      expect(state["args"]).to eq(%w[state pull])
      expect(state["dir"]).to end_with("/scratch/repo/tf-config/projects/shadetree")
      expect(state["env"].keys).not_to include("TF_VAR_vsphere_password", "TF_VAR_cloudflare_api_token", "TF_VAR_opnsense_api_key")
      target, source, network = tool_calls("terraform", "plan")
      expect(target["dir"]).to end_with("/roots/ci/repo/tf-config/tenants/ci")
      expect(source["dir"]).to end_with("/roots/legacy_shadetree/repo/tf-config/projects/shadetree")
      expect(network["dir"]).to end_with("/roots/network/repo/tf-config/projects/network")
      [ target, source ].each do |vm_root|
        expect(vm_root["env"]).to include("TF_VAR_vsphere_password" => "vsphere-#{'p' * 20}", "TF_VAR_cloudflare_api_token" => "cf-token-#{'c' * 30}")
        expect(vm_root["env"].values).not_to include(opnsense_key, opnsense_secret)
      end
      expect(network["env"]).to include("TF_VAR_opnsense_api_key" => opnsense_key, "TF_VAR_opnsense_api_secret" => opnsense_secret)
      expect(network["env"].keys).not_to include("TF_VAR_vsphere_password", "TF_VAR_cloudflare_api_token")
      expect(guest).to have_received(:dhcp).with("sandbox")
      expect(lines(change.plan_run)).to include("sandbox's record imports as #{MovePlans::RECORD_ID}, and its services file moves unchanged.")
    end

    it "takes its deploy key's file into the new tenant, as main has it, and a revert takes it back (DEPLOY-KEY-INSTANCE)" do
      source, target = %w[projects/shadetree tenants/ci].map { "tf-config/#{_1}/instance_sandbox.deploy.pub" }
      fake.join("files", source).write("#{public_key} sandbox-deploy-key\n")
      old = [ { "fingerprint" => console_key(:second), "on" => "2026-12-28" } ]
      old_source, old_target = [ source, target ].map { _1.sub(".pub", ".old") }
      fake.join("files", old_source).write(Generated::OldKeysFile.new(tenant: "legacy/shadetree", name: "sandbox", keys: old).content)
      change = proposed
      expect(change.files.last(4)).to eq([ { "deploy_key" => { "tenant" => "ci", "name" => "sandbox", "public_key" => public_key } }, { "delete" => source }, { "old_keys" => { "tenant" => "ci", "name" => "sandbox", "keys" => old } }, { "delete" => old_source } ]), change.failure
      expect(change.paths.last(4)).to eq([ target, source, old_target, old_source ])
      fake.join("apply_fails_ci").write("")
      revert = approved(change).revert!(actor: operator)
      expect([ source, target ].map { fake.join("files", _1).exist? }).to eq([ false, true ])
      plans(target: empty_plan, source: empty_plan, network: empty_plan)
      revert = propose(revert)
      expect(revert.files.last(4)).to eq([ { "deploy_key" => { "tenant" => "legacy/shadetree", "name" => "sandbox", "public_key" => public_key } }, { "delete" => target }, { "old_keys" => { "tenant" => "legacy/shadetree", "name" => "sandbox", "keys" => old } }, { "delete" => old_target } ]), revert.failure
      expect(revert.state).to eq("waiting_for_approval")
    end

    it "refuses a static address, a source state with VM-ONE-SHAPE's old addresses or without the VM, a services file edited by hand, and a forbidden plan" do
      allow(guest).to receive(:dhcp).and_return(false)
      change = proposed
      expect(change).to have_attributes(state: "failed", failure: "sandbox's guest tools report a static address: it wouldn't take one from ci's DHCP")

      allow(guest).to receive(:dhcp).and_raise(VsphereGuestinfo::Error, "unreachable")
      fake.join("state_shadetree.json").write("")
      expect(lines(proposed.plan_run || Run.where(job_type: "propose").last)).to include("Couldn't ask vSphere whether sandbox uses DHCP (unreachable): make sure it does before approving.")

      allow(guest).to receive(:dhcp).and_return(nil)
      old = source_state.deep_dup.tap { _1["resources"].last["instances"].first.delete("index_key") }
      fake.join("state_shadetree.json").write(old.to_json)
      change = proposed
      expect(change.failure).to eq("Apply shadetree (Legacy) once to record VM-ONE-SHAPE's moves first: its state still has module.sandbox's old addresses")
      expect(lines(change.plan_run || Run.where(job_type: "propose").last)).to include("sandbox's guest tools don't say whether it uses DHCP: make sure it does, or the move stops waiting for its tenant address.")

      fake.join("state_shadetree.json").write(source_state.merge("resources" => source_state["resources"].first(1)).to_json)
      expect(proposed.failure).to eq("shadetree (Legacy)'s state has no DNS record at module.sandbox: refresh, and move an instance the console sees in its state")
      bad_id = source_state.deep_dup.tap { _1["resources"].last["instances"].first["attributes"]["zone_id"] = "nope" }
      fake.join("state_shadetree.json").write(bad_id.to_json)
      expect(proposed.failure).to eq("sandbox's DNS record in shadetree (Legacy)'s state has no zone and record ID to import")
      fake.join("state_shadetree.json").write("")
      expect(proposed.failure).to eq("shadetree (Legacy)'s state has no instance at module.sandbox: refresh, and move an instance the console sees in its state")
      fake.join("state_shadetree.json").write("{")
      expect(proposed.failure).to eq("terraform state pull gave no JSON state")

      fake.join("state_shadetree.json").write(source_state.to_json)
      fake.join("files/tf-config/projects/shadetree/instance_sandbox.services.yml").write("postgres: {}\n")
      expect(proposed.failure).to eq("tf-config/projects/shadetree/instance_sandbox.services.yml isn't on main as the console wrote it: nothing was pushed")

      fake.join("files/tf-config/projects/shadetree/instance_sandbox.services.yml").write(services)
      FileUtils.mkdir_p(fake.join("files/tf-config/tenants/ci"))
      fake.join("files/tf-config/tenants/ci/import_sandbox.tf").write(Generated::Header.wrap("# left behind\n"))
      expect(proposed.failure).to eq("tf-config/tenants/ci/import_sandbox.tf isn't as the move expects on main (updated): nothing was pushed")

      FileUtils.rm_f(fake.join("files/tf-config/tenants/ci/import_sandbox.tf"))
      plans(target: move_target_plan(imports: [ :vm ]))
      expect(proposed.failure).to eq("ci's plan would leave module.sandbox.cloudflare_record.this[0] unimported, which a move never does: nothing was applied")
      expect(RootHold.count).to eq(0)
    end
  end

  describe "the run" do
    it "merges holding the three roots, runs the five steps in order under the locks, moves the records, and opens the tidy change" do
      locks = []
      allow(Runs::TerraformLock).to receive(:hold).and_wrap_original { |original, key, &block| locks << key && original.call(key, &block) }
      change = proposed
      locks.clear # the propose run's read of the source's state
      show("ci", 3, move_dns_plan) # propose's plan, the apply's, then the record's
      holds = nil
      allow_any_instance_of(Runs::ApplyJob).to receive(:terraform_apply).and_wrap_original do |original, *args|
        holds ||= RootHold.order(:root).pluck(:root, :change_request_id)
        original.call(*args)
      end
      change = approved(change)

      expect(holds).to eq([ [ "tf-config/projects/network", change.id ], [ "tf-config/projects/shadetree", change.id ], [ "tf-config/tenants/ci", change.id ] ])
      expect(change).to have_attributes(state: "applied", move_step: "done", merge_sha:)
      expect(RootHold.count).to eq(0)
      applies = tool_calls("terraform", "apply").map { _1["dir"][%r{tf-config/\w+/\w+\z}] }
      expect(applies).to eq(%w[tf-config/tenants/ci tf-config/projects/shadetree tf-config/projects/network tf-config/tenants/ci])
      expect(locks.first(3)).to eq([ "legacy/shadetree", "ci", "network" ]) # step 1's; each step's apply takes them in this order
      expect(tool_calls("terraform", "plan").last["args"]).to include("-target=module.sandbox.cloudflare_record.this")
      expect(guest).to have_received(:reboot).with("sandbox")

      moved = Instance.find(sandbox.id)
      expect(moved).to have_attributes(tenant: "ci", name: "sandbox", disk_label: "disk0", guest_grows_disk: true)
      expect(InstanceService.where(name: "sandbox").pluck(:tenant)).to eq([ "ci" ])
      expect(SizeSample.where(name: "sandbox").pluck(:tenant)).to eq([ "ci" ])
      expect(PostgresRead.where(name: "sandbox").pluck(:tenant)).to eq([ "ci" ])
      # Its access as main has it is the move's (review of #249, item 8): smtp_relay, which runner holds for ci, is no
      # longer counted as sandbox's, so retiring runner warns that ci loses it.
      moved_access = change.files.find { _1.key?("access") }.dig("access", "state")
      expect(ChangeRequest.access_state(moved)).to eq(moved_access)
      expect(moved_access["egress"].map { _1["alias"] }).to eq([ "github" ])
      expect(ChangeRequest.access_states["sandbox"]).to eq([ moved_access ])
      expect(RetireRequest.new(instance: moved).tenant_egress).to eq(moved_access["egress"])
      expect(TenantDeletion.new(tenant: Tenant.find_by!(key: "ci")).send(:naming)).to include("sandbox")
      log = lines(change.apply_run)
      expect(log).to include("Holding tf-config/tenants/ci, tf-config/projects/shadetree, and tf-config/projects/network until the move is done.",
                             "Step 1 done: sandbox and its DNS record are in ci's state, and its card is on t_ci.",
                             "Step 2 done: shadetree (Legacy)'s root forgot sandbox; nothing was destroyed.", "Step 3 done: sandbox's egress rules are tenant ci's.",
                             "Restarting sandbox so it asks the tenant's DHCP for an address.", "sandbox has 10.27.192.3 on tenant ci's 10.27.192.0/28.", "Applied sandbox's DNS record.")
      expect(log.join("\n")).to include("Update anything that still holds 10.28.0.22: fleet-cmdb's host record", "Step 5 done: sandbox's instance, services, backup policy and history")
      expect(Run.where(job_type: "plan").pluck(:root)).to contain_exactly("ci", "legacy/shadetree")
      expect(Run.where(job_type: "services_restart")).to be_empty # its services file lists no docker (MOVE-RESTARTS-SERVICES)

      tidy = change.tidy_change
      expect(tidy).to have_attributes(kind: "tidy", root: "ci", source_root: "legacy/shadetree", move_change_request: change, state: "proposing",
                                      paths: [ "tf-config/tenants/ci/import_sandbox.tf", "tf-config/projects/shadetree/removed_sandbox.tf" ])
      expect(log.join("\n")).to include("Change ##{tidy.id} deletes import_sandbox.tf and removed_sandbox.tf")
      expect(change.tidy_due?).to be(false)

      # Until the tidy change is applied, the VM isn't resized or retired, and no move of its name starts.
      moved.update!(num_cpus: 1, memory_mb: 2048, disk_gb: 20)
      expect(RetireRequest.new(instance: moved).refusal).to eq("sandbox's move's tidy change (##{tidy.id}) is still open: apply it first.")
      expect(ResizeRequest.new(instance: moved).refusal).to eq("sandbox's move's tidy change (##{tidy.id}) is still open: apply it first.")
      expect(MoveRequest.new(instance: moved).refusal).to eq("The tidy change of move ##{change.id} (##{tidy.id}) is still open: apply it first.")

      plans(target: empty_plan, source: empty_plan)
      tidy = propose(tidy)
      expect(tidy).to have_attributes(state: "waiting_for_approval")
      expect(tidy.plan_run.summary).to eq("ci: No changes. legacy/shadetree: No changes.")
      expect(tidy.tidy_plans_empty?).to be(true)
      tidy = apply_follow_up(tidy)
      expect(tidy.state).to eq("applied")
      expect(fake.join("files/tf-config/tenants/ci/import_sandbox.tf")).not_to exist
      expect(RetireRequest.new(instance: moved.reload).refusal).to be_nil
    end

    it "takes a rebuild marker's creation in a tidy's or a revert's plan for nothing (VOLUME-REBUILD; review of #359)" do
      marker = resource_change("module.sandbox.terraform_data.rebuild", "terraform_data", %w[create], after: { "input" => "42" })
      check = Object.new.extend(Runs::ChangeRequestWork)
      both = Runs::CombinedPlan.new({ "ci" => Runs::TerraformPlan.new(plan_document([ marker ])), "legacy/shadetree" => Runs::TerraformPlan.new(empty_plan) })
      %w[tidy revert].each { |kind| expect(check.send(:refuse_unless_empty!, both, ChangeRequest.new(kind:))).to be_nil }
    end

    it "refuses a tidy plan that isn't empty, and the approval of one whose plans aren't" do
      show("ci", 3, move_dns_plan)
      change = approved
      tidy = change.tidy_change
      plans(target: move_target_plan(imports: []), source: empty_plan)
      tidy = propose(tidy)
      expect(tidy.failure).to start_with("a tidy change's plans must show no changes, but they would update module.sandbox.vsphere_virtual_machine.this (ci)")
      tidy.update_columns(state: "waiting_for_approval", plan_hash: "x")
      expect(tidy.approve!(actor: operator, plan_hash: "x")).to be(false)
    end

    it "offers the tidy change again when opening it failed" do
      show("ci", 3, move_dns_plan)
      allow_any_instance_of(ChangeRequest).to receive(:propose_tidy!).and_raise(ActiveRecord::RecordInvalid)
      change = approved
      expect(change.state).to eq("applied")
      expect(lines(change.apply_run)).to include("Couldn't take the move's next step (RecordInvalid); the change's page offers it again.")
      expect(change.tidy_due?).to be(true)
    end

    # MOVE-RESTARTS-SERVICES: a done move of a VM with docker starts a services_restart run in the target, in its own
    # rescue, so a tidy change that couldn't be opened never skips it, and a restart that can't start leaves the move done.
    it "starts a restart of the moved VM's services when it has docker, whatever became of the tidy change" do
      InstanceService.where(name: "sandbox").update_all(services: { "docker" => {}, "postgres" => {} })
      show("ci", 3, move_dns_plan)
      allow_any_instance_of(ChangeRequest).to receive(:propose_tidy!).and_raise(ActiveRecord::RecordInvalid)
      change = approved
      expect(change).to have_attributes(state: "applied", move_step: "done")
      restart = Run.find_by!(job_type: "services_restart")
      expect(restart).to have_attributes(root: "ci", parameters: { "tenant" => "ci", "instance" => "sandbox" }, started_by_type: "operator", started_by_id: operator.id)
      expect(lines(change.apply_run)).to include("Couldn't take the move's next step (RecordInvalid); the change's page offers it again.",
                                                 "Restarting sandbox's Docker and its long-lived containers so they take tenant ci's network settings: run ##{restart.id}.")

      # Already on its way, or refused: logged, and the move stays done.
      log = RunLog.new(change.apply_run)
      job = Runs::ApplyJob.new
      job.send(:restart_services, change, change.apply_run, log)
      expect(lines(change.apply_run).last).to eq("A restart of sandbox's services is already on its way.")
      allow(Runs).to receive(:restart_services!).and_raise(Runs::Refused.new("tenant" => "is not a tenant"))
      job.send(:moved_on, change, change.apply_run, log)
      expect(lines(change.apply_run).last).to eq("Couldn't start the restart of sandbox's services (Refused): start it from its Services tab.")
      expect(change.reload.state).to eq("applied")
    end

    it "waits for a new approval when the merged commit's plans aren't the approved ones, holding the roots" do
      change = proposed
      plans(network: move_network_plan) # main's network project now plans differently
      change = approved(change)
      expect(change).to have_attributes(state: "waiting_for_approval", merge_sha:, move_step: nil)
      expect(RootHold.where(change_request: change).count).to eq(3)
      expect(change.reject!(actor: operator)).to be(false) # merged: only its own ways out
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "goes on when main moved elsewhere since the approval, and waits for a new one when it changed one of the three roots (owner, 2026-12-26)" do
      answer("diff", "tf-config/projects/network/access_other.tf")
      change = approved(proposed.tap { answer("parent", "e" * 40) })
      expect(change).to have_attributes(state: "waiting_for_approval", move_step: nil)
      expect(lines(change.apply_run)).to include("Main had moved since the approval, and tf-config/projects/network/access_other.tf changed.")
      expect(tool_calls("terraform", "apply")).to be_empty

      show("ci", 4, move_dns_plan) # its record's, after the two plans of its three roots and the proposal's
      fake.join("diff").delete # main moves again, elsewhere, after the new approval
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      answer("head", "f" * 40)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload).to have_attributes(state: "applied", move_step: "done")
      expect(AuditEvent.where(action: "change_request.same_plan").sole.target_id).to eq(change.id)
    end

    it "refuses at merge when a change opened on a held root meanwhile, holding nothing" do
      change = proposed
      other = ChangeRequest.create!(root: "network", title: "runner's access", kind: "access", state: "waiting_for_approval", **ChangeRequest.requested_by(operator),
                                    files: [ { "delete" => Generated::AccessFile.path_for("runner") } ])
      change = approved(change)
      expect(change).to have_attributes(state: "waiting_for_approval", merge_sha: nil, approved_plan_hash: nil)
      expect(lines(Run.where(job_type: "apply").last)).to include("Failed: Change ##{other.id} is open on network: finish it first: nothing was merged")
      expect(RootHold.count).to eq(0)
      WebMock.reset_executed_requests!
    end

    it "refuses at merge when another move took a root just now" do
      change = proposed
      allow(RootHold).to receive(:take!).and_raise(ActiveRecord::RecordNotUnique)
      change = approved(change)
      expect(change).to have_attributes(state: "waiting_for_approval", merge_sha: nil)
      expect(lines(Run.where(job_type: "apply").last)).to include("Failed: another move took one of its roots just now: nothing was merged")
    end

    it "keeps the holds when GitHub's answer to the merge is lost, and lets Plan again settle it (review of #248, item 1)" do
      change = proposed
      on_main(change)
      check_runs(change)
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 502)
      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 502)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload).to have_attributes(state: "failed", merge_sha: nil, plan_again?: true)
      expect(RootHold.where(change_request: change).count).to eq(3) # it may have merged

      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42")
        .to_return(status: 200, body: { merged: false, merge_commit_sha: nil, head: { sha: "b" * 40 } }.to_json, headers: { "Content-Type" => "application/json" })
      expect(change.plan_again!(actor: operator)).to be(true)
      propose(change)
      expect(change.reload.failure).to eq("pull request #42 wasn't merged: the console closes it; make a new request")
      expect(RootHold.count).to eq(0)
    end

    it "lets go of the holds when GitHub says the head moved" do
      change = proposed
      on_main(change)
      check_runs(change)
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 409)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload.merge_sha).to be_nil
      expect(RootHold.count).to eq(0)
    end

    it "lets go of the holds when the merge is refused" do
      change = proposed
      on_main(change)
      check_runs(change, ci_passed, []) # passed when the apply waited for it (before any hold), then gone by the merge: refused, holds taken
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", merge_sha: nil)
      expect(RootHold.count).to eq(0)
    end

    it "lets go of the holds when GitHub refuses the merge, as while a required check still runs (review of #253)" do
      change = proposed
      on_main(change)
      check_runs(change)
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 405, body: { message: "Pull Request is not mergeable" }.to_json)
      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: { merged: false, head: { sha: "b" * 40 } }.to_json)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", merge_sha: nil)
      expect(change.failure).to start_with("GitHub refused to merge pull request #42 (HTTP 405: Pull Request is not mergeable): nothing was merged.")
      expect(RootHold.count).to eq(0)
    end

    it "refuses a move another change blocks at once, taking nothing, rather than after waiting for CI" do
      change = proposed
      on_main(change)
      check_runs(change, [ { status: "in_progress" } ])
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      other = ChangeRequest.new(root: "network", title: "x", kind: "access", state: "waiting_for_approval", **ChangeRequest.requested_by(operator),
                                files: [ { "delete" => Generated::AccessFile.path_for("runner") } ], target_path: Generated::AccessFile.path_for("runner"))
      other.save!(validate: false)
      Runs::ApplyJob.perform_now(change.reload.apply_run_id)
      expect(change.apply_run.reload).to have_attributes(state: "failed", parked_until: nil)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", merge_sha: nil)
      expect(change.failure).to eq("Change ##{other.id} is open on network: finish it first: nothing was merged")
      expect(RootHold.count).to eq(0)
    end
  end

  describe "the steps recorded (CHANGE-STEPS)", :records_steps do
    let(:all_steps) { %w[final_checks connect release outbound_rules restart_instance new_address dns_name move_records] }

    before { show("ci", 3, move_dns_plan) }

    it "are the move's, then the restart of its containers" do
      InstanceService.where(name: "sandbox").update_all(services: { "docker" => {} })
      change = approved
      expect(steps_of(change)).to eq(all_steps.map { "#{_1} done" } + [ "restart_containers follows" ])
      expect(change.steps.last.run).to eq(Run.find_by!(job_type: "services_restart"))
    end

    it "say there was nothing to restart" do
      allow(guest).to receive(:ipv4).and_return("10.27.192.4")
      expect(steps_of(approved)).to include("restart_instance done there_already", "new_address done")
    end

    it "say vSphere wouldn't restart it, so it's to be restarted by hand, and wait for its address all the same" do
      allow(guest).to receive(:reboot).and_raise(VsphereGuestinfo::Error, "no privilege")
      change = approved
      expect(change.state).to eq("applied")
      expect(steps_of(change)).to include("restart_instance done restart_by_hand", "new_address done")
    end

    it "start where a resumed move goes on, the attempt that stopped keeping its own" do
      change = proposed
      fake.join("apply_fails_network").write("")
      change = approved(change)
      stopped = change.apply_run
      expect(steps_of(change)).to eq([ "final_checks done", "connect done", "release done", "outbound_rules running" ])
      FileUtils.rm_f(fake.join("apply_fails_network"))
      show("ci", 1, move_dns_plan)
      change = resume(change)
      expect(steps_of(change)).to eq(%w[final_checks outbound_rules restart_instance new_address dns_name move_records].map { "#{_1} done" })
      expect(steps_of(change, run: stopped).size).to eq(4)
    end

    it "are its tidy change's one" do
      tidy = approved.tidy_change
      plans(target: empty_plan, source: empty_plan)
      expect(steps_of(apply_follow_up(propose(tidy)))).to eq([ "final_checks done", "tidy_up done" ])
    end

    it "are a revert's: its files, then the hold" do
      FileUtils.rm(fake.join("show_ci_3.json"))
      change = proposed
      fake.join("apply_fails_ci").write("")
      revert = approved(change).revert!(actor: operator)
      plans(target: empty_plan, source: empty_plan, network: empty_plan)
      revert = propose(revert)
      FileUtils.rm_f(fake.join("apply_fails_ci"))
      expect(steps_of(apply_follow_up(revert))).to eq([ "final_checks done", "put_files_back done", "release_hold done" ])
    end
  end

  describe "while a move holds its roots" do
    it "refuses other changes on them, at proposal and at apply, but lets refresh plans run" do
      change = proposed
      fake.join("apply_fails_ci").write("")
      change = approved(change)
      expect(change).to have_attributes(state: "failed", move_step: nil)
      expect(RootHold.where(change_request: change).count).to eq(3)

      runner = Instance.find_by(name: "runner")
      expect { ChangeRequest.propose!(root: "network", kind: "access", title: "x", actor: operator, files: [ { "delete" => Generated::AccessFile.path_for("runner") } ]) }
        .to raise_error(ChangeRequest::Held, "The network project is held by move ##{change.id} (sandbox): resume or finish it first.")
      expect(runner).to be_present
      expect(ChangeRequest.hold_refusal([ "network" ])).to eq("The network project is held by move ##{change.id} (sandbox): resume or finish it first.")
      form = Class.new { include ActiveModel::Model }.new.tap { |f| f.define_singleton_method(:reset_checks) { nil } }
      expect(RequestLock.hold(form) { raise ChangeRequest::Held, "held" }).to be_nil
      expect(form.errors[:base]).to eq([ "held" ])

      other = ChangeRequest.new(root: "legacy/shadetree", title: "Resize web", kind: "resize", state: "applying", approved_plan_hash: "h", approved_head_sha: "b" * 40,
                                **ChangeRequest.requested_by(operator), files: [ { "write" => values.merge("name" => "web") } ], target_path: "tf-config/projects/shadetree/instance_web.tf")
      other.save!(validate: false) # opened before the move held its roots
      run = Runs.start!(job_type: "apply", parameters: { root: "legacy/shadetree", change_request: other.id }, actor: operator)
      Runs::ApplyJob.perform_now(run.id)
      expect(other.reload).to have_attributes(state: "waiting_for_approval", approved_plan_hash: nil)
      expect(lines(run)).to include("Failed: Tenant shadetree (Legacy) is held by move ##{change.id} (sandbox): resume or finish it first; nothing was merged")
      other.update_columns(state: "applying", approved_plan_hash: "h", approved_head_sha: "b" * 40, merge_sha: "f" * 40)
      run = Runs.start!(job_type: "apply", parameters: { root: "legacy/shadetree", change_request: other.id }, actor: operator)
      Runs::ApplyJob.perform_now(run.id)
      expect(other.reload).to have_attributes(state: "failed", failure: "Tenant shadetree (Legacy) is held by move ##{change.id} (sandbox): resume or finish it first")

      plan = Runs.start!(job_type: "plan", parameters: { root: "legacy/shadetree" }, actor: operator)
      plans(source: move_source_plan)
      Runs::PlanJob.perform_now(plan.id)
      expect(plan.reload.state).to eq("succeeded")
      expect(Instance.find(sandbox.id)).to have_attributes(tenant: "legacy/shadetree", removed_at: nil) # instance sync leaves it to step 5
      expect(InstanceService.find_by(tenant: "legacy/shadetree", name: "sandbox")).to be_present
    end
  end

  describe "a failed step, then Resume" do
    it "step 1: records what the target's state holds, and resumes with what's left of the import" do
      change = proposed
      fake.join("apply_fails_ci").write("")
      target_holds("module.sandbox.vsphere_virtual_machine.this", "module.sandbox.data.cloudflare_zone.this[0]")
      change = approved(change)
      expect(change).to have_attributes(state: "failed", move_step: nil, move_target_state: [ "module.sandbox.vsphere_virtual_machine.this" ], failure: "terraform exited with status 1")
      expect(change.abandon?).to be(true)
      expect(change.revert?).to be(false)
      expect(lines(change.apply_run)).to include("ci's state holds module.sandbox.vsphere_virtual_machine.this: Resume, or Abandon, which removes exactly those, then Revert.")

      FileUtils.rm_f(fake.join("apply_fails_ci"))
      plans(target: move_target_plan(imports: [ :record ]))
      show("ci", 2, move_dns_plan) # the re-plan, then the record's
      change = resume(change)
      expect(change).to have_attributes(state: "applied", move_step: "done")
      expect(lines(change.apply_run)).to include("Resuming from step 1.", "ci: 1 to import, 0 to add, 2 to change, 0 to destroy.")
      expect(AuditEvent.where(action: Audit::Actions::MOVE_RESUMED).last.changeset).to eq("step" => 1)
    end

    it "step 1: a re-plan that fails the move check stops before applying anything, and Abandon stays offered" do
      change = proposed
      fake.join("apply_fails_ci").write("")
      change = approved(change)
      FileUtils.rm_f(fake.join("apply_fails_ci"))
      fake.join("list_ci").write("garbage that can't be listed\n")
      allow_any_instance_of(Runs::ApplyJob).to receive(:state_list).and_raise(Runs::Failure.new("exit_status", "terraform exited with status 1"))
      plans(target: move_target_plan(imports: [], vm_after: move_vm_values.merge("num_cpus" => 4)))
      change = resume(change)
      expect(change).to have_attributes(state: "failed", move_step: nil)
      expect(change.failure).to include("ci's plan would change module.sandbox.vsphere_virtual_machine.this's")
      expect(lines(change.apply_run)).to include("Couldn't read ci's state (Failure): Abandon reads it again before removing anything.")
      expect(change.abandon?).to be(true)
    end

    it "step 1: a re-plan that would power it off applies nothing, whatever the move check says" do
      change = proposed
      fake.join("apply_fails_ci").write("")
      change = approved(change)
      FileUtils.rm_f(fake.join("apply_fails_ci"))
      fake.join("calls").write("")
      allow_any_instance_of(Runs::MoveCheck).to receive(:check!)
      plans(target: move_target_plan(imports: [], vm_after: move_vm_values.merge("num_cpus" => 4)))
      expect(resume(change)).to have_attributes(state: "failed", move_step: nil, failure: "the plan would power off sandbox, which the approval didn't ask about: nothing more was changed")
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "step 2: fails when the source's state still holds the VM after the forget, and resumes (review of #248, item 2)" do
      fake.join("list_shadetree").write("module.sandbox.cloudflare_record.this[0]\nmodule.web.vsphere_virtual_machine.this\n")
      change = approved
      expect(change).to have_attributes(state: "failed", move_step: "target_applied",
                                        failure: "shadetree (Legacy)'s state still holds module.sandbox.cloudflare_record.this[0] after the forget: resume to forget it again")
      expect(lines(change.apply_run).join("\n")).not_to include("module.web") # the source's state isn't logged

      fake.join("list_shadetree").write("module.web.vsphere_virtual_machine.this\n")
      show("ci", 1, move_dns_plan) # the resume plans the source and the network project, then only the record in ci
      expect(resume(change).state).to eq("applied")
    end

    it "step 2, 3 and 4 each stop with their reason and resume from where they stopped" do
      change = proposed
      fake.join("apply_fails_shadetree").write("")
      change = approved(change)
      expect(change).to have_attributes(state: "failed", move_step: "target_applied", move_step_number: 2)
      expect(change.revert? || change.abandon?).to be(false)

      FileUtils.rm_f(fake.join("apply_fails_shadetree"))
      fake.join("apply_fails_network").write("")
      change = resume(change)
      expect(change).to have_attributes(state: "failed", move_step: "forgotten")
      expect(tool_calls("terraform", "plan").last["dir"]).to end_with("/roots/network/repo/tf-config/projects/network")

      FileUtils.rm_f(fake.join("apply_fails_network"))
      allow(guest).to receive(:ipv4).and_return("10.28.0.22") # it never comes back on the tenant's /28
      stub_const("Runs::MoveWork::MOVE_TIMEOUT", 0.seconds)
      change = resume(change)
      expect(change).to have_attributes(state: "failed", move_step: "restarted")
      expect(change.failure).to eq("sandbox has no address on 10.27.192.0/28 after 0 minutes: check that its network uses DHCP, not a static address, that the uplink carries " \
                                   "VLAN 2701 and that Kea serves t_ci, then resume")
      expect(lines(change.apply_run)).to include("Still no address in 10.27.192.0/28: sandbox is in ci's state alone, on t_ci, with its egress rules moved.")

      allow(guest).to receive(:ipv4).and_return("10.27.192.3")
      show("ci", 1, move_dns_plan(extra: [ resource_change("module.runner.vsphere_virtual_machine.this", "vsphere_virtual_machine", %w[update]) ]))
      change = resume(change)
      expect(change).to have_attributes(state: "failed", move_step: "addressed")
      expect(change.failure).to eq("the plan for sandbox's DNS record also changes module.runner.vsphere_virtual_machine.this: nothing more was applied; resume once it doesn't")
      expect(guest).to have_received(:reboot).once # not again on a resume after the restart

      renamed = move_dns_plan.tap { _1["resource_changes"][0]["change"]["after"]["name"] = "other-vm" }
      show("ci", 1, renamed)
      change = resume(change)
      expect(change.failure).to eq("the plan for sandbox's DNS record also changes module.sandbox.cloudflare_record.this[0]: nothing more was applied; resume once it doesn't")

      show("ci", 1, plan_document([]))
      change = resume(change)
      expect(change).to have_attributes(state: "applied", move_step: "done")
      expect(lines(change.apply_run)).to include("sandbox's DNS record already has its new address.")
    end

    it "step 4: a guest already on the target's /28 isn't restarted, and vSphere's errors say so" do
      allow(guest).to receive(:ipv4).and_return("10.27.192.4")
      allow(guest).to receive(:reboot).and_raise(VsphereGuestinfo::Error, "no privilege")
      show("ci", 3, move_dns_plan)
      change = approved
      expect(change.state).to eq("applied")
      expect(guest).not_to have_received(:reboot)

      change.update_columns(state: "failed", move_step: "network_applied")
      allow(guest).to receive(:ipv4).and_return(nil, "10.27.192.4")
      show("ci", 1, move_dns_plan)
      expect(resume(change).state).to eq("applied")
      expect(lines(change.apply_run)).to include("vSphere wouldn't restart sandbox (no privilege): restart it by hand now; the worker waits for its new address.")

      change.update_columns(state: "failed", move_step: "network_applied")
      allow(guest).to receive(:ipv4).and_return(nil)
      allow(guest).to receive(:reboot).and_return(false)
      expect(resume(change).failure).to eq("vSphere has no VM named sandbox to restart: its network card moved; find it, then resume")

      allow(guest).to receive(:ipv4).and_raise(VsphereGuestinfo::Error, "down")
      expect(resume(change).failure).to eq("the worker couldn't read sandbox over the vSphere API (down): resume once it can")

      ci.update!(state: "awaiting_assignment")
      expect(resume(change).failure).to eq("tenant ci isn't ready any more: sandbox's card moved, but nothing else was done")
    end

    it "step 5: records move all or none, and resume runs the transaction again" do
      show("ci", 3, move_dns_plan)
      calls = 0
      allow(RootHold).to receive(:release!).and_wrap_original { |original, change| (calls += 1) == 1 ? raise(ActiveRecord::StatementInvalid, "lost") : original.call(change) }
      change = approved
      expect(change).to have_attributes(state: "failed", move_step: "dns")
      expect(Instance.find(sandbox.id).tenant).to eq("legacy/shadetree")
      change = resume(change)
      expect(change).to have_attributes(state: "applied", move_step: "done")
      expect(Instance.find(sandbox.id).tenant).to eq("ci")
    end

    it "refuses a resume when main changed a held root since the merge" do
      change = proposed
      fake.join("apply_fails_ci").write("")
      change = approved(change)
      answer("log_out", "#{'9' * 40}\n#{'8' * 40}\n")
      change = resume(change)
      expect(change.failure).to eq("main changed tf-config/tenants/ci, tf-config/projects/shadetree, and tf-config/projects/network in 8888888 since the move merged " \
                                   "(a pull request merged by hand): resume refuses; review that commit, then revert it or finish the move by hand")
      expect(tool_calls("git", "log").last["args"]).to eq([ "log", "--format=%H", "#{merge_sha}..HEAD", "--", "tf-config/tenants/ci", "tf-config/projects/shadetree", "tf-config/projects/network" ])
    end

    it "keeps its holds and its step when the worker stops mid-run, and resumes" do
      change = proposed
      fake.join("apply_fails_shadetree").write("")
      change = approved(change)
      expect(change.resume!(actor: operator)).to be(true)
      run = change.reload.apply_run
      run.update_columns(state: "running", heartbeat_at: 10.minutes.ago)
      Runs.recover_interrupted!
      expect(change.reload).to have_attributes(state: "failed", move_step: "target_applied")
      expect(change.failure).to start_with("Interrupted: the worker stopped while this run was running")
      expect(RootHold.where(change_request: change).count).to eq(3)

      FileUtils.rm_f(fake.join("apply_fails_shadetree"))
      show("ci", 1, move_dns_plan)
      expect(resume(change).state).to eq("applied")
    end
  end

  describe "the ways out of a failed step 1" do
    it "reverts when nothing was imported: the files go back, every plan is empty, and the holds lift" do
      change = proposed
      fake.join("apply_fails_ci").write("")
      change = approved(change)
      expect(change).to have_attributes(move_target_state: [], revert?: true, abandon?: false)
      expect(lines(change.apply_run)).to include("ci's state holds nothing of sandbox: Revert is offered.")

      revert = change.revert!(actor: operator)
      expect(revert).to have_attributes(kind: "revert", root: "ci", source_root: "legacy/shadetree", move_change_request: change, title: "Revert move ##{change.id}: sandbox back in shadetree (Legacy)")
      expect(revert.paths).to eq([ "tf-config/projects/shadetree/instance_sandbox.tf", "tf-config/projects/shadetree/instance_sandbox.services.yml",
                                   "tf-config/projects/shadetree/removed_sandbox.tf", "tf-config/tenants/ci/instance_sandbox.tf", "tf-config/tenants/ci/instance_sandbox.services.yml",
                                   "tf-config/tenants/ci/import_sandbox.tf", "tf-config/projects/network/access_sandbox.tf" ])
      expect(change.revert?).to be(false) # one at a time
      expect(ChangeRequest.access_states["sandbox"]).to include(access) # the open revert's
      plans(target: empty_plan, source: empty_plan, network: empty_plan)
      revert = propose(revert)
      expect(revert.state).to eq("waiting_for_approval")
      FileUtils.rm_f(fake.join("apply_fails_ci")) # its applies change nothing
      expect(lines(revert.plan_run)).to include("ci's state holds nothing of sandbox: its files can go back.")
      revert = apply_follow_up(revert)
      expect(revert.state).to eq("applied")
      expect(change.reload).to have_attributes(state: "superseded", pending?: false)
      expect(RootHold.count).to eq(0)
      expect(fake.join("files/tf-config/projects/shadetree/instance_sandbox.tf").read).to eq(Generated::InstanceFile.new(tenant: "legacy/shadetree", **values.symbolize_keys).content)
      expect(fake.join("files/tf-config/projects/shadetree/instance_sandbox.services.yml").read).to eq(services)
      expect(fake.join("files/tf-config/tenants/ci/import_sandbox.tf")).not_to exist
      expect(lines(revert.apply_run)).to include("Move ##{change.id} is reverted: sandbox stays in shadetree (Legacy), and the holds on its three roots are lifted.")
      expect(MoveRequest.new(instance: sandbox.reload, target: "ci").refusal).to be_nil
      expect(ChangeRequest.access_state(sandbox)).to eq(access) # the revert's, newer than the move's (review of #249, item 8)
    end

    it "applies a revert all or none: a stop between its state and its move's leaves both as they were (review of #248, item 3)" do
      change = proposed
      fake.join("apply_fails_ci").write("")
      change = approved(change)
      revert = change.revert!(actor: operator)
      expect(change.reload.resumable?).to be(false) # not while its revert is open (item 4)
      expect(change.resume!(actor: operator)).to be(false)
      plans(target: empty_plan, source: empty_plan, network: empty_plan)
      revert = propose(revert)
      FileUtils.rm_f(fake.join("apply_fails_ci"))
      allow(RootHold).to receive(:release!).and_wrap_original { |original, held| held.kind == "move" ? raise(ActiveRecord::StatementInvalid, "the worker stopped") : original.call(held) }
      revert = apply_follow_up(revert)
      expect(revert).to have_attributes(state: "failed", merge_sha: "e" * 40, plan_again?: true)
      expect(change.reload.state).to eq("failed")
      expect(RootHold.where(change_request: change).count).to eq(3)

      allow(RootHold).to receive(:release!).and_call_original
      expect(revert.plan_again!(actor: operator)).to be(true)
      shows_reset
      revert = propose(revert)
      answer("head", "e" * 40)
      revert.approve!(actor: operator, plan_hash: revert.plan_hash)
      Runs::ApplyJob.perform_now(revert.reload.apply_run_id)
      expect(revert.reload.state).to eq("applied")
      expect(change.reload.state).to eq("superseded")
      expect(RootHold.count).to eq(0)
    end

    it "refuses a revert whose target state holds the VM after all, and offers Abandon again" do
      change = proposed
      fake.join("apply_fails_ci").write("")
      change = approved(change)
      revert = change.revert!(actor: operator)
      target_holds("module.sandbox.vsphere_virtual_machine.this")
      revert = propose(revert)
      expect(revert.failure).to eq("ci's state holds module.sandbox.vsphere_virtual_machine.this: abandon the move's import first, then revert")
      expect(change.reload).to have_attributes(move_target_state: [ "module.sandbox.vsphere_virtual_machine.this" ], abandon?: true)
    end

    it "abandons a half-done import: removes exactly the import's addresses the target holds, audits them, then offers Revert" do
      change = proposed
      fake.join("apply_fails_ci").write("")
      target_holds("module.sandbox.vsphere_virtual_machine.this", "module.runner.vsphere_virtual_machine.this")
      change = approved(change)
      run = change.abandon!(actor: operator)
      expect(run).to have_attributes(job_type: "abandon", root: "ci", parameters: { "root" => "ci", "change_request" => change.id })
      expect(change.abandon?).to be(false) # one at a time
      expect(change.resume!(actor: operator)).to be(false)
      Runs::AbandonJob.perform_now(run.id)
      expect(run.reload.state).to eq("succeeded")
      rm = tool_calls("terraform", "state").find { _1["args"][1] == "rm" }
      expect(rm["args"]).to eq([ "state", "rm", "-lock-timeout=5m", "module.sandbox.vsphere_virtual_machine.this" ])
      expect(rm["env"].keys).not_to include("TF_VAR_vsphere_password", "TF_VAR_cloudflare_api_token")
      expect(fake.join("list_ci").read).to eq("module.runner.vsphere_virtual_machine.this\n")
      expect(lines(run)).to include("terraform state list, before: module.sandbox.vsphere_virtual_machine.this", "terraform state list, after: nothing of sandbox",
                                    "Removed module.sandbox.vsphere_virtual_machine.this from ci's state, and nothing else.", "Revert is offered on the change's page.")
      expect(AuditEvent.where(action: Audit::Actions::MOVE_ABANDONED).last.changeset).to eq("root" => "tf-config/tenants/ci", "removed" => [ "module.sandbox.vsphere_virtual_machine.this" ])
      expect(change.reload).to have_attributes(move_target_state: [], revert?: true)

      again = Runs.start!(job_type: "abandon", parameters: { root: "ci", change_request: change.id }, actor: operator)
      Runs::AbandonJob.perform_now(again.id)
      expect(lines(again)).to include("ci's state held none of the import's addresses: nothing was removed.")
    end

    it "refuses to abandon an import whose card already moved, and needs no provider's credential" do
      change = proposed
      fake.join("apply_fails_ci").write("")
      target_holds("module.sandbox.vsphere_virtual_machine.this")
      change = approved(change)
      fake.join("state_ci.json").write({ "resources" => [
        { "module" => "module.sandbox", "mode" => "managed", "type" => "vsphere_virtual_machine", "name" => "this", "instances" => [ { "attributes" => { "network_interface" => [ { "network_id" => "HaNetwork-t_ci" } ] } } ] },
        { "module" => "module.placement", "mode" => "data", "type" => "vsphere_network", "name" => "tenant", "instances" => [ { "index_key" => 0, "attributes" => { "id" => "HaNetwork-t_ci" } } ] }
      ] }.to_json)
      %w[vsphere cloudflare].each { Integration.for(_1).destroy! }
      run = change.abandon!(actor: operator)
      Runs::AbandonJob.perform_now(run.id)
      expect(lines(run)).to include("Failed: sandbox's card is already on tenant ci's port group in its state: Abandon would strand it. Resume finishes the move; nothing was removed")
      expect(tool_calls("terraform", "state").map { _1["args"][1] }).not_to include("rm")
      expect(fake.join("list_ci").read).to eq("module.sandbox.vsphere_virtual_machine.this\n")
    end

    it "refuses to abandon anything but a failed step 1's own import file" do
      change = proposed
      fake.join("apply_fails_shadetree").write("")
      change = approved(change)
      run = Runs.start!(job_type: "abandon", parameters: { root: "ci", change_request: change.id }, actor: operator)
      Runs::AbandonJob.perform_now(run.id)
      expect(lines(run)).to include("Failed: move ##{change.id} isn't stopped at step 1: only a failed step 1 is abandoned")

      change.update_columns(move_step: nil)
      fake.join("files/tf-config/tenants/ci/import_sandbox.tf").write("import {}\n")
      run = Runs.start!(job_type: "abandon", parameters: { root: "ci", change_request: change.id }, actor: operator)
      Runs::AbandonJob.perform_now(run.id)
      expect(lines(run)).to include("Failed: tf-config/tenants/ci/import_sandbox.tf isn't on main as the console wrote it: nothing was removed")

      fake.join("files/tf-config/tenants/ci/import_sandbox.tf").write(Generated::Header.wrap("import {\n  to = module.runner.vsphere_virtual_machine.this\n  id = \"x\"\n}\n"))
      run = Runs.start!(job_type: "abandon", parameters: { root: "ci", change_request: change.id }, actor: operator)
      Runs::AbandonJob.perform_now(run.id)
      expect(lines(run)).to include("Failed: the import file names module.runner.vsphere_virtual_machine.this, not the move's two addresses: nothing was removed")

      on_main(change)
      target_holds("module.sandbox.vsphere_virtual_machine.this")
      allow_any_instance_of(Runs::AbandonJob).to receive(:state_list).and_return([ "module.sandbox.vsphere_virtual_machine.this" ])
      run = Runs.start!(job_type: "abandon", parameters: { root: "ci", change_request: change.id }, actor: operator)
      Runs::AbandonJob.perform_now(run.id)
      expect(lines(run)).to include("Failed: module.sandbox.vsphere_virtual_machine.this is still in the state after terraform state rm")

      expect { Runs.start!(job_type: "abandon", parameters: { root: "legacy/shadetree", change_request: change.id }, actor: operator) }
        .to raise_error(Runs::Refused, /change_request is not a move into this root/)
    end
  end
end
