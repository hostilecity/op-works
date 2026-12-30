require "rails_helper"

# An instance's rename end to end (INSTANCE-RENAME; the stand-ins are in spec/support/rename_runs.rb): proposed, approved
# once, merged with its roots held, then its steps; and each step stopped, with what is true then and how it is finished.
RSpec.describe "Rename jobs" do
  include_context "a rename's runs"

  describe "proposing" do
    it "writes every file that names it in one commit, and plans its tenant's root and the network project" do
      change = proposed
      expect(change).to have_attributes(state: "waiting_for_approval", failure: nil, roots: %w[shop network], held_roots: %w[shop network ci])
      expect(tool_calls("git", "add").sole["args"].drop(2)).to match_array(change.paths)
      written = change.file_operations.filter_map { |operation, file| [ file.path, file.content ] if operation == :write }.to_h
      expect(YAML.safe_load(written["tf-config/tenants/shop/instance_shop-1.services.yml"])).to eq(instance_services.merge("backup_agent" => backups.merge("folder" => "web-1")))
      expect(YAML.safe_load(written["tf-config/tenants/ci/instance_edge-1.services.yml"]).dig("cloudflare_tunnel", "routes", 0)).to eq(route("app.example.net", "shop-1"))
      expect(change.plan_run.summary).to start_with("shop: ")
      expect(lines(change.plan_run)).to include("No DNS record in Cloudflare for shop-1-vm.example.net.")
      pull = nil
      expect(a_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").with { |request| pull = JSON.parse(request.body)["body"] }).to have_been_made
      expect(pull).to include("Renames `web-1` to `shop-1` and its DNS name `web-1-vm.example.net` to `shop-1-vm.example.net` (INSTANCE-RENAME), planned in `tf-config/tenants/shop`, `tf-config/projects/network`")
    end

    it "takes its deploy key's file along, as main has it (DEPLOY-KEY-INSTANCE)" do
      main_file("tf-config/tenants/shop/instance_web-1.deploy.pub", "#{public_key} web-1-deploy-key\n")
      change = proposed
      expect(change).to have_attributes(state: "waiting_for_approval", failure: nil)
      expect(change.files.last(2)).to eq([ { "deploy_key" => { "tenant" => "shop", "name" => "shop-1", "public_key" => public_key } }, { "delete" => "tf-config/tenants/shop/instance_web-1.deploy.pub" } ])
      expect(change.rename_refusal).to be_nil # it is what a rename opened now would write
      expect(tool_calls("git", "add").sole["args"].last(2)).to eq(%w[tf-config/tenants/shop/instance_shop-1.deploy.pub tf-config/tenants/shop/instance_web-1.deploy.pub])
      change.update_columns(state: "rejected")
      main_file("tf-config/tenants/shop/instance_web-1.deploy.pub", "x\n")
      expect(proposed.failure).to include("instance_web-1.deploy.pub isn't one public key").and include("Nothing was pushed")
    end

    it "takes the list of the deploy keys that were taken off it along too, with a key or without" do
      old = [ { "fingerprint" => console_key(:second), "on" => "2026-12-28" } ]
      main_file("tf-config/tenants/shop/instance_web-1.deploy.old", Generated::OldKeysFile.new(tenant: "shop", name: "web-1", keys: old).content)
      change = proposed
      expect(change).to have_attributes(state: "waiting_for_approval", failure: nil)
      expect(change.files.last(2)).to eq([ { "old_keys" => { "tenant" => "shop", "name" => "shop-1", "keys" => old } }, { "delete" => "tf-config/tenants/shop/instance_web-1.deploy.old" } ])
      expect(change.rename_refusal).to be_nil
    end

    it "keeps the first folder of its backups through a second rename, and writes none on the way back to that name" do
      job = Object.new.extend(Runs::RenameFiles)
      repo = fake.join("files")
      renamed = lambda do |from, to, folder|
        services = instance_services.merge("backup_agent" => backups.merge("folder" => folder).compact)
        main_file("tf-config/tenants/shop/instance_#{from}.services.yml", services_file("shop", from, services).content)
        change = ChangeRequest.new(kind: "rename", root: "shop", renamed_from: from, target_path: "tf-config/tenants/shop/instance_#{to}.tf")
        YAML.safe_load(job.send(:renamed_services, change, repo, catalog, { "name" => to, "from" => from }))["backup_agent"]["folder"]
      end
      expect(renamed.("web-1", "shop-1", nil)).to eq("web-1")
      expect(renamed.("shop-1", "store-1", "web-1")).to eq("web-1")
      expect(renamed.("store-1", "web-1", "web-1")).to be_nil
    end

    it "refuses a DNS name Cloudflare has a record of, and pushes nothing" do
      records!("shop-1-vm.example.net", found: [ { id: "r" } ])
      change = proposed
      expect(change.failure).to eq("shop-1-vm.example.net already has a DNS record in Cloudflare: choose another DNS name, or remove it there first. Nothing was pushed")
      expect(tool_calls("git", "push")).to be_empty
    end

    it "refuses when Cloudflare can't say, or has no such zone" do
      stub_request(:get, %r{/dns_records}).to_raise(Errno::ECONNREFUSED)
      expect(proposed.state).to eq("failed")
      allow(Integrations::Cloudflare).to receive(:zones).and_return([])
      expect(proposed.failure).to eq("example.net isn't a zone the Cloudflare token can edit: nothing was pushed")
    end

    it "refuses when main names it in a file the console hasn't seen" do
      main_file("tf-config/projects/fleet/instance_other.services.yml", services_file("legacy/fleet", "other", tunnel_services(route("b.example.net", "web-1"))).content)
      expect(proposed.failure).to eq("tf-config/projects/fleet/instance_other.services.yml on main names web-1, which the console hasn't seen yet: refresh, then rename it again. Nothing was changed")
      main_file("tf-config/projects/network/access_web-1.tf", "# by hand\n")
      expect(proposed.failure).to start_with("tf-config/projects/fleet/instance_other.services.yml and tf-config/projects/network/access_web-1.tf on main name web-1")
      expect(tool_calls("git", "push")).to be_empty
    end

    it "refuses a services file that is gone, edited or no longer allowed" do
      path = "tf-config/tenants/shop/instance_web-1.services.yml"
      main_file(path, "docker: {}\n")
      expect(proposed.failure).to eq("#{path} isn't on main as the console wrote it: nothing was pushed")
      main_file(path)
      expect(proposed.failure).to eq("#{path} isn't on main as the console wrote it: nothing was pushed")
      main_file(path, Generated::Header.wrap("nothing_known: {}\n"))
      expect(proposed.failure).to start_with("#{path} on main can't be written again (")
    end

    it "refuses a new file main has already" do
      main_file("tf-config/tenants/shop/instance_shop-1.tf", Generated::InstanceFile.new(tenant: "shop", **rename_values("shop-1", "num_cpus" => 4).symbolize_keys).content)
      expect(proposed.failure).to eq("tf-config/tenants/shop/instance_shop-1.tf isn't as the rename expects on main (updated): nothing was pushed")
      expect(tool_calls("git", "push")).to be_empty
    end

    it "refuses a plan that would delete or replace the VM, its disk or its volume" do
      replaced = rename_plan.tap { |plan| plan.instance_variable_get(:@plan)["resource_changes"].first["change"]["actions"] = %w[delete create] }
      [ replaced, rename_plan(extra: [ planned("vsphere_virtual_disk.web-1_data", "delete", before: volume_file(Renames::VOLUME, 10)) ]) ].each do |plan|
        plans(shop: plan)
        expect(proposed).to have_attributes(state: "failed", merge_sha: nil)
      end
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "changes the DNS name alone: the instance's file and its rules, with no services file and no module moved" do
      records!("store.example.net")
      plans(shop: rename_plan("web-1", "web-1", dns: %w[web-1-vm store]), network: no_plan)
      change = proposed("web-1", "store")
      expect(change).to have_attributes(state: "waiting_for_approval", failure: nil, paths: %w[tf-config/tenants/shop/instance_web-1.tf tf-config/projects/network/access_tenant_shop.tf])
    end
  end

  describe "the run" do
    it "checks it gets in, merges holding the roots, and does each step, keeping the instance's row and all its records" do
      volume = Volume.create!(tenant: "shop", address: "vsphere_virtual_disk.web-1_data", path: Renames::VOLUME, name: "data", instance_name: "web-1", attached_to: "web-1", observed_at: Time.current)
      mac = MacAddress.create!(number: 1, tenant: "shop", address: "00:50:56:00:00:01", instance_name: "web-1")
      SizeSample.create!(tenant: "shop", name: "web-1", kind: "filesystem", subject: "/", bytes: 1, capacity: 2, taken_at: Time.current)
      PostgresRead.create!(tenant: "shop", name: "web-1", read_at: Time.current, data: {})
      earlier = Runs.start!(job_type: "plan", parameters: { root: "shop" }, actor: operator).tap { _1.update_columns(state: "succeeded", finished_at: Time.current) }
      held = nil
      allow_any_instance_of(Runs::ApplyJob).to receive(:terraform_apply).and_wrap_original { |original, *args| (held ||= RootHold.order(:root).pluck(:root)) && original.call(*args) }
      change = approved

      expect(change).to have_attributes(state: "applied", failure: nil, rename_step: "done", merge_sha:)
      expect(held).to eq(%w[tf-config/projects/network tf-config/tenants/ci tf-config/tenants/shop])
      expect(RootHold.count).to eq(0)
      expect(applied_roots).to eq(%w[shop network])
      expect(playbooks).to eq([ %w[hostname.yml web-1-vm.example.net reach], %w[playbook.yml edge-1-vm.example.net cloudflare_tunnel], %w[playbook.yml edge-1-vm.example.net cloudflare_tunnel], %w[hostname.yml shop-1-vm.example.net] ])

      expect(web.reload).to have_attributes(name: "shop-1", address: "module.shop-1", dns_name: "shop-1-vm.example.net", tenant: "shop", removed_at: nil, file_values: rename_values("shop-1"))
      expect(Instance.where(name: "web-1")).to be_empty
      [ InstanceService, SizeSample, PostgresRead ].each { expect(_1.where(tenant: "shop").pluck(:name)).to eq([ "shop-1" ]) }
      expect(InstanceService.for(web).services["backup_agent"]).to eq(backups.merge("folder" => "web-1"))
      expect(InstanceService.find_by(name: "edge-1").services.dig("cloudflare_tunnel", "routes", 0, "vm")).to eq("shop-1")
      expect(volume.reload).to have_attributes(instance_name: "shop-1", attached_to: "shop-1", address: "vsphere_virtual_disk.web-1_data", path: Renames::VOLUME)
      expect(mac.reload.instance_name).to eq("shop-1")
      expect(earlier.reload.parameters).to eq("root" => "shop")
      renamed = AuditEvent.where(action: Audit::Actions::INSTANCE_RENAMED).sole
      expect(renamed.changeset).to include("name" => %w[web-1 shop-1], "dns_name" => %w[web-1-vm.example.net shop-1-vm.example.net])
      expect(lines(change.apply_run)).to include("web-1 answers at 10.27.192.3.", "web-1 is shop-1 in the console, with its history.", "edge-1 now reaches shop-1-vm.example.net.",
                                                 "The hostname is shop-1, and stays shop-1 after a restart.", "web-1 is shop-1 everywhere.")
      expect(Run.where(job_type: "plan").where.not(id: earlier).pluck(:root)).to eq([ "shop" ])
    end

    it "gets in at its own address with its pinned key, which moves to the new name and is never trusted afresh" do
      approved
      reach, check, tunnel, hostname = connections
      expect(checks).to eq(%w[playbook.yml])
      expect(reach).to include("ansible_host" => "10.27.192.3", "ansible_user" => "engineer")
      expect(reach["ansible_ssh_args"]).to include("HostKeyAlias=web-1-vm.example.net", "StrictHostKeyChecking=yes")
      expect([ check, tunnel ].map { [ _1["ansible_host"], _1["ansible_ssh_args"].include?("HostKeyAlias") ] }).to eq([ [ nil, false ] ] * 2)
      expect(hostname["ansible_host"]).to eq("10.27.192.3")
      expect(hostname["ansible_ssh_args"]).to include("HostKeyAlias=shop-1-vm.example.net", "StrictHostKeyChecking=yes")
      expect(keys_of("shop-1-vm.example.net")).to eq([ host_key ])
      expect(keys_of("web-1-vm.example.net")).to be_empty
      names = JSON.parse(tool_calls("ansible-playbook").last["args"].find { _1.include?("hostname_name") })
      expect(names).to eq("hostname_name" => "shop-1", "hostname_fqdn" => "shop-1-vm.example.net", "hostname_old_names" => [ "web-1" ], "hostname_old_fqdns" => [ "web-1-vm.example.net" ])
    end

    it "goes on when main moved elsewhere since the approval (owner, 2026-12-26)" do
      change = approved { answer("parent", "e" * 40) }
      expect(change.state).to eq("applied")
      expect(lines(change.apply_run).join("\n")).to include("Its new plan is the one that was approved, so the change goes on.")
      watched = tool_calls("git", "diff").sole["args"]
      expect(watched).to include(":(literal)tf-config/tenants/shop", ":(literal)tf-config/projects/network", ":(literal)ansible", ":(glob)tf-config/**/*.services.yml", ":(glob)tf-config/projects/*/instance_*.tf", ":(glob)tf-config/tenants/*/instance_*.tf")
    end

    it "waits for a new approval when main moved and a tunnel's services file, or another tenant's instance file, changed" do
      %w[instance_edge-1.services.yml instance_edge-1.tf].each_with_index do |file, i|
        answer("diff", "tf-config/tenants/ci/#{file}")
        change = i.zero? ? approved { answer("parent", "e" * 40) } : ChangeRequest.where(kind: "rename").sole
        if i == 1 # approved again, merged by now, and main moves again
          change.approve!(actor: operator, plan_hash: change.plan_hash)
          answer("head", "f" * 40)
          perform(Runs::ApplyJob, change.reload.apply_run_id, change)
        end
        expect(change.state).to eq("waiting_for_approval")
        expect(lines(change.apply_run)).to include("Main had moved since the approval, and tf-config/tenants/ci/#{file} changed.")
      end
      expect(applied_roots).to be_empty
    end

    it "changes a DNS name alone with no look at the hostname" do
      records!("store.example.net")
      plans(shop: rename_plan("web-1", "web-1", dns: %w[web-1-vm store]), network: no_plan)
      fake.join("inventory_old.json").write({ "_meta" => { "hostvars" => { "web-1-vm.example.net" => { "instance_tenant" => "shop", "instance_name" => "web-1" }, "edge-1-vm.example.net" => { "instance_tenant" => "ci", "instance_name" => "edge-1" } } } }.to_json)
      addresses["web-1"] = "10.27.192.3"
      change = proposed("web-1", "store")
      moved = JSON.parse(fake.join("inventory_old.json").read.gsub("web-1-vm.example.net", "store.example.net"))
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return do
        merged_main(change)
        fake.join("inventory_old.json").write(moved.to_json)
        answer("head", merge_sha)
        { status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" } }
      end
      change = approved(change)
      expect(change).to have_attributes(state: "applied", failure: nil, rename_step: "done")
      expect(playbooks.last).to eq(%w[playbook.yml edge-1-vm.example.net cloudflare_tunnel])
      expect(web.reload).to have_attributes(name: "web-1", dns_name: "store.example.net")
      expect(keys_of("store.example.net")).to eq([ host_key ])
      expect(lines(change.apply_run)).to include("web-1's DNS name is store.example.net.")
    end

    # TUNNEL-ORIGIN-CERT: another route of that tunnel, which is no reason to leave the instance's old name on it.
    it "isn't stopped by a new route whose app cloudflared wouldn't take, and says on its page that it was held back" do
      %w[old new].each do |which|
        inventory = JSON.parse(fake.join("inventory_#{which}.json").read)
        inventory["_meta"]["hostvars"]["edge-1-vm.example.net"]["cloudflare_tunnel_routes"] = [ route("late.example.net", "app-1") ]
        fake.join("inventory_#{which}.json").write(inventory.to_json)
      end
      TunnelRead.create!(tenant: "ci", name: "edge-1", vm: { "live" => { "routes" => [ route("late.example.net", "app-1") ], "unchecked" => [], "renamed" => "", "at" => Time.current.iso8601 } })
      play = fake.join("play_playbook_edge-1-vm.example.net")
      play.write(%(    "msg": #{"OP_WORKS_ORIGINS #{{ problems: [ { hostname: "late.example.net", problem: "expired" } ] }.to_json}".to_json}\n) + play.read)
      change = approved
      words = "late.example.net was held back, so it has no route yet. app-1's certificate for late.example.net has expired. Renew it, then use Check and approve on edge-1's Services tab."
      expect(change).to have_attributes(state: "applied", failure: nil, rename_step: "done", held_back: { "late.example.net" => words })
      plays = tool_calls("ansible-playbook").select { _1["args"].include?("playbook.yml") }
      expect(plays.map { _1["args"].join(" ") }).to all(include('"cloudflare_tunnel_hold":true', '"cloudflare_tunnel_before":[{'))
      expect(plays.map { _1["env"]["ANSIBLE_DISPLAY_OK_HOSTS"] }.uniq).to eq([ "True" ]) # or the report isn't printed
    end

    it "changes a name alone, leaving its DNS name, its tunnel and its pinned key" do
      web.update!(file_values: rename_values("web-1", dns_name: "store"), dns_name: "store.example.net")
      main_file("tf-config/tenants/shop/instance_web-1.tf", Generated::InstanceFile.new(tenant: "shop", **web.file_values.symbolize_keys).content)
      %w[old new].each { |side| fake.join("inventory_#{side}.json").write(fake.join("inventory_#{side}.json").read.gsub(/(web|shop)-1-vm.example.net/, "store.example.net")) }
      ansible_answers("hostname", "store.example.net")
      known_hosts.write("store.example.net #{host_key}\n")
      ChangeRequest.where(kind: "access").delete_all
      main_file(Generated::TenantAccessFile.path_for("shop"))
      plans(shop: rename_plan(dns: %w[store store]))
      change = approved(proposed("shop-1", "store"))
      expect(change).to have_attributes(state: "applied", failure: nil, roots: %w[shop])
      expect(playbooks.map(&:first)).to eq(%w[hostname.yml hostname.yml])
      expect(keys_of("store.example.net")).to eq([ host_key ])
    end
  end

  # What becomes true with the merge, not before it.
  def on_merge(&block)
    change = ChangeRequest.where(kind: "rename").last
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return do
      merge!(change)
      block.call
      { status: 200, body: { merged: true, sha: merge_sha }.to_json, headers: { "Content-Type" => "application/json" } }
    end
  end

  describe "stopped before the merge" do
    # The change waits for a new approval, with nothing merged, held or changed.
    def unmerged(change, failure)
      expect(change).to have_attributes(state: "waiting_for_approval", merge_sha: nil, approved_plan_hash: nil, rename_step: nil)
      expect(change.failure).to include(failure)
      expect(RootHold.count).to eq(0)
      expect(applied_roots).to be_empty
      expect(web.reload.name).to eq("web-1")
    end

    it "says the console can't get in" do
      change = proposed
      fake.join("play_hostname_web-1-vm.example.net").write("PLAY RECAP ****\nweb-1-vm.example.net : ok=0 changed=0 unreachable=1 failed=0\n")
      unmerged(approved(change), "Nothing was merged, and the change waits for your approval again")
    end

    it "says its address isn't known, isn't on its network, or can't be read" do
      change = proposed
      addresses.clear
      unmerged(approved(change), "web-1's guest tools report no address")
      addresses["web-1"] = "10.99.0.1"
      unmerged(approved(change), "web-1's guest tools report 10.99.0.1, not one in tenant shop's 10.27.192.0/28")
      allow(guest).to receive(:ipv4).and_raise(VsphereGuestinfo::Error, "no route")
      unmerged(approved(change), "the worker couldn't read web-1's address over the vSphere API (no route)")
    end

    it "says the console never logged in to it, rather than trust the key it offers" do
      change = proposed
      known_hosts.write("")
      change = approved(change)
      check = Run.where(job_type: "size_check").sole # what logs in to it: started here, whatever it has installed
      expect(check).to have_attributes(state: "queued", root: "shop", parameters: { "tenant" => "shop", "instance" => "web-1" }, started_by_type: "system")
      said = "The console hasn't logged in to web-1 before, so it can't tell that it is web-1. It is doing that now, by measuring its disks (run ##{check.id}): approve again once that is done. Nothing was merged"
      unmerged(change, said)
      expect(playbooks).to be_empty
      unmerged(approved(change), said) # still queued: no second one
      expect(Run.where(job_type: "size_check").count).to eq(1)
    end

    it "says a tunnel that routes to it can't be updated" do
      change = proposed
      fails("playbook", "edge-1-vm.example.net")
      unmerged(approved(change), "Ansible didn't finish on edge-1 (0 unreachable, 1 failed). Nothing was merged")
      expect(checks).to eq(%w[playbook.yml])
    end

    it "says a tunnel that routes to it has a hostname whose sign-in isn't in place (Runs::SignInFirst)" do
      change = proposed
      file = Generated::AccessControlFile.new(tenant: "shop", name: "web-1", hostnames: [ { "hostname" => "app.example.net", "allow" => "owner-only", "session" => "24h", "bypass" => [] } ])
      main_file(file.path, file.content)
      main_file("tf-config/shared.tfvars", %(cloudflare_account_id = "#{'a' * 32}"\n))
      stub_request(:get, %r{/access/apps\?}).to_return(status: 200, body: { result: [], result_info: { total_pages: 1 } }.to_json)
      unmerged(approved(change), "main has a sign-in for app.example.net that isn't in place in Cloudflare, so it isn't brought online: put shop back as it should be first, then try again. Nothing was changed. Nothing was merged")
      expect(checks).to be_empty
    end

    it "says something else in its roots differs from main, planned with the pull request merged into main as it is now" do
      change = proposed
      plans(shop: rename_plan(extra: [ planned("module.db-1.vsphere_virtual_machine.this", "update", before: old_vm("db-1", memory: 8192), after: old_vm("db-1")) ]))
      unmerged(approved(change), "shop's plan would update module.db-1.vsphere_virtual_machine.this, which this rename never does. If main holds a change that wasn't applied, apply it first")
      expect(tool_calls("git", "merge").sole["args"]).to eq([ "merge", "--no-commit", "--no-ff", "b" * 40 ])
      expect(tool_calls("git", "push").size).to eq(1) # the proposal's
    end

    it "says main changed the same files, or the branch isn't what was approved" do
      change = proposed
      answer("merge_fails", "")
      unmerged(approved(change), "main changed the same files since this was opened: reject it, then rename again")
      answer("fetch_head", "9" * 40)
      unmerged(approved(change), "console/change-#{change.id} isn't at the commit you approved any more")
    end

    it "fails, rather than wait for approval, when the worker is stopping" do
      change = proposed
      allow_any_instance_of(Runs::RenameAnsible).to receive(:reach).and_raise(Runs::Failure.new("interrupted", "the worker stopped ansible-playbook"))
      expect(approved(change)).to have_attributes(state: "failed", merge_sha: nil)
    end

    it "says a record of the new DNS name was made since" do
      change = proposed
      records!("shop-1-vm.example.net", found: [ { id: "r" } ])
      unmerged(approved(change), "shop-1-vm.example.net already has a DNS record in Cloudflare")
    end

    it "says main names it somewhere new, and what blocks it now" do
      change = proposed
      main_file("tf-config/projects/network/access_web-1.tf", "# by hand\n")
      unmerged(approved(change), "tf-config/projects/network/access_web-1.tf on main names web-1")
      main_file("tf-config/projects/network/access_web-1.tf")
      unmerged(approved(change) { web.update!(power_state: "off") }, "web-1 is powered off")
    end

    it "says another change took one of its roots just now" do
      change = proposed
      allow(RootHold).to receive(:take!).and_raise(ActiveRecord::RecordNotUnique)
      unmerged(approved(change), "another change took one of its roots just now: nothing was merged")
    end

    it "fails with nothing merged when Instance access isn't set up any more" do
      change = proposed
      Integration.for("vm_access").destroy!
      stub_ci(ci_passed, branch: change.branch)
      change.update_columns(state: "applying", approved_plan_hash: change.plan_hash, approved_head_sha: change.head_sha, approved_by_label: "x", approved_at: Time.current)
      run = Runs.start!(job_type: "apply", parameters: { root: "shop", change_request: change.id }, actor: operator)
      Runs::ApplyJob.perform_now(run.id)
      expect(change.reload.failure).to include("Instance access is not set up in Settings, Integrations")
      expect(change.merge_sha).to be_nil
    end

    it "refuses a run with no approval" do
      change = proposed
      change.update_columns(state: "applying", approved_plan_hash: change.plan_hash, approved_by_label: "x", approved_at: Time.current)
      allow_any_instance_of(ChangeRequest).to receive(:approved_head_sha).and_return(nil)
      run = Runs.start!(job_type: "apply", parameters: { root: "shop", change_request: change.id }, actor: operator)
      Runs::ApplyJob.perform_now(run.id)
      expect(change.reload.failure).to eq("the change has no approval")
    end
  end

  describe "what vSphere reports moving between the approval and the merged commit's plan" do
    let(:reads) { ->(**now) { rename_plan(vm: { before: old_vm("web-1", volumes: [ Renames::VOLUME ], **now), after: old_vm("web-1", volumes: [ Renames::VOLUME ], **now).merge("name" => "shop-1") }) } }

    it "needs no second approval" do
      plans(shop: reads.(change_version: "a", guest_ip_addresses: %w[192.0.2.10]))
      change = approved(proposed) { plans(shop: reads.(change_version: "b", guest_ip_addresses: %w[192.0.2.10 172.17.0.1])) }
      expect(change).to have_attributes(state: "applied", rename_left?: false)
    end

    it "still stops at a power-off, whatever the rename check and the fingerprint say" do
      change = proposed
      allow_any_instance_of(Runs::RenameCheck).to receive(:check!)
      allow_any_instance_of(Runs::CombinedPlan).to receive(:approved_as?).and_return(true)
      change = approved(change) { plans(shop: reads.(num_cpus: 1).tap { |plan| plan.resource_changes.first["change"]["after"]["num_cpus"] = 2 }) }
      expect(change).to have_attributes(state: "waiting_for_approval", needs_power_off: true)
      expect(lines(change.apply_run).last).to include("the plan would power off shop-1, which the approval didn't ask about")
      expect(applied_roots).to be_empty
    end

    it "is still bound to by an approval from before that was so, which waits for another one" do
      plans(shop: reads.(change_version: "a"))
      change = proposed
      whole = Runs::CombinedPlan.new("shop" => reads.(change_version: "a"), "network" => rename_rules_plan).fingerprint(whole: true)
      change.update_columns(plan_hash: whole)
      expect(approved(change) { plans(shop: reads.(change_version: "b")) }).to have_attributes(state: "waiting_for_approval", merge_sha:)
      expect(applied_roots).to be_empty
      expect(approved(change)).to have_attributes(state: "applied")
    end
  end

  describe "stopped after the merge" do
    it "waits for a new approval when the merged commit plans something else, and is applied from that one" do
      change = proposed
      plans(shop: rename_plan(vm: { unknown: { "change_version" => true } }))
      change = approved(change)
      expect(change).to have_attributes(state: "waiting_for_approval", merge_sha:, rename_step: nil)
      expect(RootHold.count).to eq(3)
      expect(change.reject!(actor: operator)).to be(false)
      expect(applied_roots).to be_empty
      expect(approved(change)).to have_attributes(state: "applied", rename_step: "done")
    end

    it "in its own root: nothing is renamed in the console, the roots stay held, and Plan again finishes it with the rest left" do
      change = proposed
      fake.join("apply_fails_shop").write("")
      change = approved(change)
      expect(change).to have_attributes(state: "failed", rename_step: nil, plan_again?: true, rename_left?: false)
      expect(RootHold.count).to eq(3)
      expect(web.reload.name).to eq("web-1")
      expect(keys_of("web-1-vm.example.net")).to eq([ host_key ])

      # The VM was renamed and the old record deleted; the new one wasn't made.
      FileUtils.rm_f(fake.join("apply_fails_shop"))
      addresses["shop-1"] = addresses.delete("web-1")
      left = rename_plan("shop-1", "shop-1", dns: %w[shop-1-vm shop-1-vm])
      plans(shop: left)
      change = planned_again(change)
      expect(change).to have_attributes(state: "applied", failure: nil, rename_step: "done")
      expect(web.reload.name).to eq("shop-1")
      expect(keys_of("shop-1-vm.example.net")).to eq([ host_key ])
    end

    it "in the network project: the instance has its new name, and Plan again applies the rules alone" do
      change = proposed
      fake.join("apply_fails_network").write("")
      change = approved(change)
      expect(change).to have_attributes(state: "failed", rename_step: "renamed", plan_again?: true, rename_left?: false)
      expect(change.retry_rename!(actor: operator)).to be(false)
      expect(web.reload.name).to eq("shop-1")
      expect(RootHold.count).to eq(3)

      FileUtils.rm_f(fake.join("apply_fails_network"))
      plans(shop: no_plan)
      fake.join("calls").write("")
      change = planned_again(change)
      expect(change).to have_attributes(state: "applied", rename_step: "done")
      expect(applied_roots).to eq(%w[network])
      expect(AuditEvent.where(action: Audit::Actions::INSTANCE_RENAMED).count).to eq(1)
    end

    # Once its Terraform is done it ends applied, holding nothing, so nothing left of it keeps another change waiting.
    it "on a tunnel: the hostname is changed all the same, nothing is held, and Try again does that tunnel alone" do
      change = proposed
      change = approved(change) { on_merge { fails("playbook", "edge-1-vm.example.net") } }
      expect(change).to have_attributes(state: "applied", rename_step: "done", rename_left: { "tunnels" => [ %w[ci edge-1] ] }, rename_left?: true, plan_again?: false, pending?: false,
                                        failure: "edge-1's tunnel wasn't updated: Ansible didn't finish on edge-1 (0 unreachable, 1 failed).")
      expect(change.apply_run.reload.state).to eq("failed")
      expect(RootHold.count).to eq(0)
      expect(playbooks.last.first).to eq("hostname.yml")
      expect(ServicesRequest.new(instance: Instance.find_by!(name: "edge-1")).pending_change).to be_nil
      expect(RetireRequest.new(instance: web.reload).blocked&.target).not_to eq(change)

      expect(retried(change)).to have_attributes(state: "applied", rename_left?: true) # still broken: the same again
      ansible_answers("playbook", "edge-1-vm.example.net")
      fake.join("calls").write("")
      change = retried(change)
      expect(change).to have_attributes(state: "applied", failure: nil, rename_step: "done", rename_left?: false)
      expect(tool_calls("terraform")).to be_empty
      expect(playbooks).to eq([ %w[playbook.yml edge-1-vm.example.net cloudflare_tunnel] ])
      expect(RootHold.count).to eq(0)
      expect(AuditEvent.where(action: Audit::Actions::RENAME_RETRIED).last.changeset).to eq("left" => { "tunnels" => [ %w[ci edge-1] ] })
      expect(change.retry_rename!(actor: operator)).to be(false)
    end

    it "on its hostname: the play's own words, and Try again changes the hostname alone" do
      change = proposed
      fails("hostname", "shop-1-vm.example.net", message: "OP_WORKS_HOSTNAME /etc/hosts still has web-1")
      change = approved(change)
      expect(change).to have_attributes(state: "applied", rename_left: { "hostname" => "web-1" }, failure: "Its hostname couldn't be changed: /etc/hosts still has web-1.")
      expect([ RebuildRequest, RetireRequest ].map { _1.new(instance: web.reload).blocked&.target }).not_to include(change)

      fails("hostname", "shop-1-vm.example.net")
      expect(retried(change).failure).to eq("Ansible didn't finish on shop-1 (0 unreachable, 1 failed).")
      ansible_answers("hostname", "shop-1-vm.example.net")
      fake.join("calls").write("")
      expect(retried(change)).to have_attributes(state: "applied", rename_left?: false, failure: nil)
      expect(playbooks).to eq([ %w[hostname.yml shop-1-vm.example.net] ])
    end

    it "with no address to reach it at any more: says so, and leaves the hostname" do
      change = approved(proposed) { on_merge { addresses.clear } }
      expect(change).to have_attributes(state: "applied", rename_left: { "hostname" => "web-1" }, failure: "shop-1's guest tools report no address.")
    end

    it "with both left: says each, and the holds of a retry whose worker died are let go" do
      change = proposed
      fails("hostname", "shop-1-vm.example.net")
      change = approved(change) { on_merge { fails("playbook", "edge-1-vm.example.net") } }
      expect(change.failure).to eq("edge-1's tunnel wasn't updated: Ansible didn't finish on edge-1 (0 unreachable, 1 failed). Ansible didn't finish on shop-1 (0 unreachable, 1 failed).")
      expect(change.retry_rename!(actor: operator)).to be(true)
      expect(RootHold.pluck(:root)).to eq(%w[tf-config/tenants/ci])
      change.reload.apply_run.update_columns(state: "running", started_at: 1.hour.ago, heartbeat_at: 1.hour.ago)
      Runs.recover_interrupted!
      expect(change.reload).to have_attributes(state: "applied", rename_left: { "tunnels" => [ %w[ci edge-1] ], "hostname" => "web-1" })
      expect(RootHold.count).to eq(0)
    end

    it "stops for a worker that is stopping, leaving the rest to Try again" do
      change = proposed
      allow_any_instance_of(Runs::RenameAnsible).to receive(:update_tunnel).and_wrap_original do |original, *args, **options|
        options[:check] ? original.call(*args, **options) : raise(Runs::Failure.new("interrupted", "the worker stopped ansible-playbook"))
      end
      change = approved(change)
      expect(change).to have_attributes(state: "applied", rename_left: { "tunnels" => [ %w[ci edge-1] ], "hostname" => "web-1" }, failure: "the worker stopped ansible-playbook")
      expect(playbooks.last.first).to eq("playbook.yml") # the check
    end

    it "with its pinned key gone: says that it can't get in, and takes no other" do
      change = approved(proposed) do
        fails("hostname", "shop-1-vm.example.net")
        on_merge { known_hosts.write("") }
      end
      expect(change).to have_attributes(state: "applied", rename_left: { "hostname" => "web-1" })
      expect(lines(change.apply_run)).to include("Its SSH host key wasn't moved to its new name: the worker has no pinned SSH host key for web-1-vm.example.net.")
      expect(connections.last["ansible_ssh_args"]).to include("StrictHostKeyChecking=yes")
    end

    it "says what was changed by hand since, where to put it back, and never to apply main" do
      drifted = lambda do |plan, address, was, now|
        type = address.include?("opnsense") ? firewall_alias("opw_x", "192.0.2.1") : old_vm("db-1")
        plan.(extra: [ planned(address, "update", before: type.merge(was), after: type.merge(now)) ])
      end
      change = approved(proposed) { on_merge { plans(shop: drifted.(method(:rename_plan), "module.db-1.vsphere_virtual_machine.this", { "memory" => 8192 }, { "memory" => 4096 })) } }
      expect(change).to have_attributes(state: "failed", rename_step: nil, plan_again?: true)
      expect(change.failure).to eq("shop's plan would update module.db-1.vsphere_virtual_machine.this (memory is 8192, not 4096), which this rename never does. " \
                                   "Something was changed by hand: put it back in ESXi or Cloudflare, then try again. Don't apply main. Nothing more was changed")
      plans(network: drifted.(method(:rename_rules_plan), "module.tenant[\"ci\"].opnsense_firewall_alias.net[0]", { "content" => %w[192.0.2.9] }, { "content" => %w[192.0.2.1] }))
      expect(change.plan_again!(actor: operator)).to be(true)
      expect(propose(change).failure).to include("(content is 192.0.2.9, not 192.0.2.1)", "put it back in OPNsense, then try again. Don't apply main")
      plans
      change.reload.plan_again!(actor: operator)
      expect(approved(propose(change))).to have_attributes(state: "applied", rename_left?: false)
    end
  end

  describe "what settles what is left" do
    let(:left) { { "tunnels" => [ %w[ci edge-1] ], "hostname" => "web-1" } }
    let(:change) do
      approved(proposed) do
        fails("hostname", "shop-1-vm.example.net")
        on_merge { fails("playbook", "edge-1-vm.example.net") }
      end
    end

    before { expect(change.rename_left).to eq(left) }

    it "is a services change applied to the tunnel, and a rebuild for the hostname" do
      ChangeRequest.settle_renames!(tunnel: %w[ci other])
      ChangeRequest.settle_renames!(rebuilt: %w[shop other])
      expect(change.reload.rename_left).to eq(left)
      ChangeRequest.settle_renames!(tunnel: %w[ci edge-1])
      expect(change.reload).to have_attributes(rename_left: { "hostname" => "web-1" }, failure: be_present)
      ChangeRequest.settle_renames!(rebuilt: %w[shop shop-1])
      expect(change.reload).to have_attributes(rename_left?: false, failure: nil)
    end

    it "is its next rename, which has it left instead; and a tunnel's own rename is followed" do
      # Its tunnel file isn't from a change here, so the request would refuse it.
      files = [ { "write" => rename_values("edge-2", "volumes" => []), "moved_from" => "edge-1" }, { "delete" => "tf-config/tenants/ci/instance_edge-1.tf" } ]
      tunnels = ChangeRequest.create!(root: "ci", kind: "rename", title: "x", state: "rejected", files:, renamed_from: "edge-1", rename_facts: { "dns" => %w[edge-1-vm.example.net edge-2-vm.example.net] }, **ChangeRequest.requested_by(operator))
      ChangeRequest.transaction { Instance.rename_records!(tunnels) }
      expect(change.reload.left_tunnels).to eq([ %w[ci edge-2] ])
      again = rename_change!(web.reload, name: "store-1", dns_label: "shop-1-vm", state: "rejected")
      again.files.each { |file| file["services"]&.merge!("content" => "{}\n") } # as the worker leaves them
      ChangeRequest.transaction { Instance.rename_records!(again) }
      expect(change.reload.rename_left?).to be(false)
      expect(again.rename_left).to eq("tunnels" => [ %w[ci edge-2] ], "hostname" => "web-1") # what the server still calls itself
    end

    it "is there from the moment there is nothing more to plan, with no rule to update" do
      ChangeRequest.where(kind: "access").delete_all
      main_file(Generated::TenantAccessFile.path_for("shop"))
      web.reload.update!(name: "web-1", address: "module.web-1", dns_name: "web-1-vm.example.net", file_values: rename_values)
      only = rename_change!(web, name: "shop-2", state: "rejected")
      only.update_columns(state: "applying", approved_plan_hash: "x", merge_sha:)
      only.files.each { |file| file["services"]&.merge!("content" => "{}\n") }
      log = RunLog.new(change.apply_run)
      job = Runs::ApplyJob.new
      allow(job).to receive_messages(apply_root: nil, steps: instance_double(Runs::StepRecorder, start: nil))
      job.send(:rename_instance, only, log, {})
      expect(only).to have_attributes(rename_step: "rules_updated", rename_applied?: true)
      only.failed!(from: "applying", message: "the worker stopped")
      expect(only.reload).to have_attributes(state: "applied", rename_left?: true)
    end

    it "is a tunnel that doesn't route to it any more" do
      main_file("tf-config/tenants/ci/instance_edge-1.services.yml", services_file("ci", "edge-1", tunnel_services(route("b.example.net", "other"))).content)
      ansible_answers("hostname", "shop-1-vm.example.net")
      expect(retried(change)).to have_attributes(rename_left?: false)
      expect(lines(change.apply_run)).to include("edge-1 has no route to shop-1 any more.")
    end

    it "isn't a tunnel whose services file is missing on main while its own file is there" do
      FileUtils.rm(fake.join("files/tf-config/tenants/ci/instance_edge-1.services.yml"))
      main_file(Generated::TunnelFile.path_for("ci", "edge-1"), "# tunnel\n")
      ansible_answers("hostname", "shop-1-vm.example.net")
      expect(retried(change)).to have_attributes(rename_left: { "tunnels" => [ %w[ci edge-1] ] }, failure: "tf-config/tenants/ci/instance_edge-1.services.yml isn't on main, so edge-1's tunnel wasn't updated.")
      FileUtils.rm(fake.join("files", Generated::TunnelFile.path_for("ci", "edge-1")))
      expect(retried(change)).to have_attributes(rename_left?: false)
    end

    it "can't be tried again while something else is open on it, or it is gone" do
      refusal = -> { change.reload.rename_retry_refusal }
      expect(refusal.call).to be_nil
      services = ChangeRequest.new(root: "ci", kind: "services", title: "x", state: "waiting_for_approval", target_path: "tf-config/tenants/ci/instance_edge-1.services.yml", files: [], **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) }
      expect(refusal.call).to eq("Change ##{services.id} is open: finish it first.")
      expect(change.retry_rename!(actor: operator)).to be(false)
      RootHold.take!(services, %w[ci])
      expect(refusal.call).to include("Tenant ci is held by")
      RootHold.delete_all
      services.update_columns(state: "rejected")
      allow(RootHold).to receive(:take!).and_raise(ActiveRecord::RecordNotUnique)
      expect(change.retry_rename!(actor: operator)).to be(false)
      web.reload.update!(removed_at: Time.current)
      expect(refusal.call).to eq("shop-1 is no longer in shop.")
    end
  end

  describe "the old DNS name while a tunnel may still send traffic to it" do
    let(:change) { approved(proposed) { on_merge { fails("playbook", "edge-1-vm.example.net") } } }
    let!(:app) { new_tenant!("app", vlan_id: 2703, subnet: "10.27.194.0/28", root_written: true) }
    let(:other) { rename_instance!("db-1", tenant: "app") }
    let(:instance_services) { {} } # its backups would hold its first name too
    let(:refusal) { "app.example.net may still go to web-1-vm.example.net: finish change ##{change.id} first" }

    # Another rename of it, its records alone.
    def then_renamed(name, dns = nil)
      again = rename_change!(web.reload, name:, dns_label: dns, state: "rejected")
      again.files.each { |file| file["services"]&.merge!("content" => "{}\n") }
      again.update_columns(state: "applied", rename_step: "done")
      ChangeRequest.transaction { Instance.rename_records!(again) }
      again
    end

    def rename_error(name, dns = nil) = RenameRequest.new(instance: other, name:, dns_label: dns).tap(&:valid?).errors[:dns_label]

    def request_error(name) = VmRequest.new(family: "debian13", tenant: "shop", name:, dns_zone: "example.net").tap(&:valid?).errors[:name]

    before { expect(change).to have_attributes(state: "applied", left_tunnels: [ %w[ci edge-1] ]) }

    it "is refused to another instance's rename and to a request, and free once the tunnel is done" do
      expect(rename_error("web-1")).to eq([ refusal ])
      expect(rename_error("db-1", "web-1-vm")).to eq([ refusal ])
      expect(request_error("web-1-vm")).to eq([ "#{refusal}. Choose another name" ])
      expect(request_error("web-1")).to be_empty # web-1.example.net, which no tunnel sends to (HOSTNAME-FIELD)
      expect(rename_error("web-1", "web-9-vm")).to be_empty # the name alone
      ChangeRequest.settle_renames!(tunnel: %w[ci edge-1])
      expect(rename_error("web-1") + rename_error("db-1", "web-1-vm") + request_error("web-1-vm")).to be_empty
    end

    # An instance made since HOSTNAME-FIELD, whose DNS name was its name.
    it "is refused just the same where it had no -vm" do
      facts = change.rename_facts
      change.update_columns(rename_facts: facts.merge("routed_dns" => facts["routed_dns"].map { _1.sub("-vm", "") }))
      expect(request_error("web-1")).to eq([ "#{refusal.sub('web-1-vm', 'web-1')}. Choose another name" ])
      expect(rename_error("db-1", "web-1")).to eq([ refusal.sub("web-1-vm", "web-1") ])
      expect(request_error("web-1-vm")).to be_empty
    end

    it "is looked at again under the request lock" do
      form = RenameRequest.new(instance: other, name: "web-1")
      facts = change.rename_facts
      change.update_columns(rename_facts: facts.merge("left" => {}))
      allow(RequestLock).to receive(:take).and_wrap_original do |original|
        original.call
        change.update_columns(rename_facts: facts)
      end
      expect(form.submit!(actor: operator)).to be_nil
      expect(form.errors[:dns_label]).to eq([ refusal ])
    end

    it "is each one of a chain, but not to the instance itself, which has the traffic" do
      last = then_renamed("store-1")
      expect(last.routed_dns).to eq(%w[web-1-vm.example.net shop-1-vm.example.net])
      expect([ "web-1", "shop-1" ].map { rename_error(_1).sole }).to all(include("finish change ##{last.id} first"))
      expect(RenameRequest.new(instance: web.reload, name: "store-1", dns_label: "web-1-vm").tap(&:valid?).errors[:dns_label]).to be_empty
      back = then_renamed("web-2", "web-1-vm")
      expect(back.routed_dns).to eq(%w[shop-1-vm.example.net store-1-vm.example.net])
    end

    it "isn't free to the instance that has its old name now, nor is one of a chain's" do
      dns = ->(instance, label) { RenameRequest.new(instance: instance.reload, name: instance.name, dns_label: label) }
      db = rename_instance!("db-1")
      of_db = rename_change!(db, name: "web-1", dns_label: "web-9-vm", state: "rejected")
      of_db.files.each { |file| file["services"]&.merge!("content" => "{}\n") }
      of_db.update_columns(state: "applied", rename_step: "done")
      ChangeRequest.transaction { Instance.rename_records!(of_db) }
      expect(db.reload).to have_attributes(name: "web-1", dns_name: "web-9-vm.example.net")
      form = dns.(db, "web-1-vm")
      expect(form.submit!(actor: operator)).to be_nil
      expect(form.errors[:dns_label]).to eq([ refusal ])

      last = then_renamed("store-1")
      %w[web-1-vm shop-1-vm].each { |label| expect(dns.(db, label).tap(&:valid?).errors[:dns_label].sole).to include("finish change ##{last.id} first") }
      expect(dns.(web, "web-1-vm").tap(&:valid?).errors[:dns_label]).to be_empty # its own traffic
    end

    it "says what frees it once the renamed one is gone" do
      web.reload.update!(removed_at: Time.current)
      expect(request_error("web-1-vm")).to eq([ "app.example.net may still go to web-1-vm.example.net: remove that route from edge-1's Cloudflare Tunnel first. Choose another name" ])
    end

    it "is also one that an open rename has or takes, or another instance's" do
      ChangeRequest.settle_renames!(tunnel: %w[ci edge-1])
      open = rename_change!(web.reload, name: "shop-1", dns_label: "store-vm")
      expect(rename_error("db-1", "store-vm")).to eq([ "store-vm.example.net is part of change ##{open.id}" ])
      expect(request_error("store-vm")).to eq([ "store-vm.example.net is part of change ##{open.id}. Choose another name" ])
      other.update!(dns_name: "cache-vm.example.net")
      expect(request_error("cache-vm")).to eq([ "cache-vm.example.net is db-1's DNS name. Choose another name" ])
    end

    it "keeps the instance from another tenant until it is finished" do
      blocked = -> { MoveRequest.new(instance: web.reload).blocked }
      expect(blocked.call).to have_attributes(message: "shop-1's rename isn't finished (change ##{change.id}): finish it first.", target: change)
      ChangeRequest.settle_renames!(tunnel: %w[ci edge-1])
      expect(blocked.call&.target).not_to eq(change)
    end
  end

  describe "beside a reboot (INSTANCE-REBOOT)" do
    def reboot!(tenant, name, **attributes)
      Run.create!(job_type: "reboot", parameters: { "tenant" => tenant, "instance" => name }, root: tenant, state: "running", started_at: Time.current, heartbeat_at: Time.current, **attributes, **Run.starter_columns(operator))
    end

    it "waits for one of an instance whose tunnel routes to it, in another tenant, with nothing merged" do
      reboot = nil
      change = approved(proposed) { reboot = reboot!("ci", "edge-1") }
      expect(change).to have_attributes(state: "applying", merge_sha: nil, apply_wait: "reboot")
      expect(change.apply_run.ci_wait["said"]).to eq("Waiting for edge-1's reboot to end first.")
      reboot.update_columns(state: "succeeded", finished_at: Time.current)
      expect(perform(Runs::ApplyJob, change.apply_run_id, change)).to have_attributes(state: "applied", rename_left?: false)
    end

    it "leaves the reboots of the one that had the name before to it" do
      reboot!("shop", "shop-1", state: "failed", failure_reason: "not_back", finished_at: Time.current, reboot: { "asked_at" => Time.current.iso8601, "outcome" => "not_back" }, created_at: 1.hour.ago)
      approved(proposed)
      expect(web.reload.name).to eq("shop-1")
      expect(Reboot.shown(web)).to be_nil
    end
  end

  describe "the names its /etc/hosts may still have" do
    def renamed(name, dns = nil, step: "done")
      change = rename_change!(web.reload, name:, dns_label: dns, state: "rejected")
      change.files.each { |file| file["services"]&.merge!("content" => "{}\n") }
      change.update_columns(state: "applied", rename_step: step)
      ChangeRequest.transaction { Instance.rename_records!(change) }
      change
    end

    it "are all since its hostname was last changed, a DNS name changed alone too" do
      renamed("web-1", "front-vm")
      expect(renamed("shop-1").hosts_names).to eq("names" => %w[web-1], "dns" => %w[web-1-vm.example.net front-vm.example.net])
      last = renamed("store-1")
      expect(last.hosts_names).to eq("names" => %w[web-1 shop-1], "dns" => %w[web-1-vm.example.net front-vm.example.net shop-1-vm.example.net])
      last.rename_done!(hostname: true)
      expect(renamed("web-2").hosts_names).to eq("names" => %w[store-1], "dns" => %w[store-1-vm.example.net])
      ChangeRequest.settle_renames!(rebuilt: %w[shop web-2])
      expect(renamed("web-3").hosts_names).to eq("names" => %w[web-2], "dns" => %w[web-2-vm.example.net])
    end
  end

  # What a plan of main that started before the rename's records changed would undo (the hourly one, or a Refresh).
  describe "a plan that started before it and records after it" do
    it "leaves both names, its volumes, its services and its tunnel's as the rename left them" do
      web.update!(fleet_host_id: 245)
      volume = Volume.create!(tenant: "shop", address: "vsphere_virtual_disk.web-1_data", path: Renames::VOLUME, name: "data", instance_name: "web-1", attached_to: "web-1", observed_at: Time.current)
      early = Run.create!(job_type: "plan", parameters: { "root" => "shop" }, root: "shop", state: "running", started_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
      old_main = Pathname(Dir.mktmpdir)
      FileUtils.cp_r(fake.join("files/."), old_main)
      expect(approved).to have_attributes(state: "applied", rename_left?: false)

      found = Runs::TerraformPlan::Instance.new(name: "web-1", address: "module.web-1", in_git: true, in_state: true, planned_action: nil, power_state: "on", num_cpus: 2, memory_mb: 4096, disk_gb: 40, ipv4: nil, dns_name: "web-1-vm.example.net",
                                                guest_id: nil, drift: [], ovf_path: nil, network: nil, declared: nil, disk_label: "disk0", disk_count: 2)
      disk = Runs::TerraformPlan::Volume.new(address: volume.address, path: volume.path, recorded_gb: 10, real_gb: nil, planned_gb: nil, actions: %w[no-op], instance: "web-1", unit_number: 1, declared_gb: 10, declared_by: "web-1")
      plan = Struct.new(:instances, :volumes).new([ found ], [ disk ])
      record = lambda do |run|
        Runs::InstanceSync.new(run:, tenant: "shop", plan:, now: Time.current).call
        Runs::VolumeSync.new(run:, tenant: "shop", plan:, now: Time.current, repo: old_main).call
        { "shop" => %w[web-1], "ci" => %w[edge-1] }.each { |tenant, names| Runs::ServicesSync.new(repo: old_main, tenant:, names:, commit_sha: main_sha, log: RunLog.new(run), since: run.started_at).call }
        TunnelRead.record_dns!(tenant: "shop", records: { "web-1" => {} }, run:, except: ChangeRequest.renames_unsettled("shop", since: run.started_at))
      end
      record.(early)
      expect(web.reload).to have_attributes(name: "shop-1", removed_at: nil, fleet_host_id: 245)
      expect(Instance.where(tenant: "shop").pluck(:name)).to eq(%w[shop-1])
      expect(volume.reload).to have_attributes(instance_name: "shop-1", attached_to: "shop-1", removed_at: nil)
      expect(InstanceService.where(tenant: "shop").pluck(:name)).to eq(%w[shop-1])
      expect(InstanceService.find_by!(name: "edge-1").services.dig("cloudflare_tunnel", "routes", 0, "vm")).to eq("shop-1")
      expect(TunnelRead.where(name: "web-1")).to be_empty

      early.update_columns(started_at: Time.current) # one started since is believed
      record.(early)
      expect(web.reload.removed_at).to be_present
    ensure
      FileUtils.rm_rf(old_main)
    end
  end

  describe "a pull request merged by hand on GitHub" do
    it "is taken as merged: held, planned, and gone on with, without a look at the instance under its old name" do
      change = approved(proposed) do
        on_github!(merged: true)
        merge!(ChangeRequest.where(kind: "rename").last)
        web.update!(power_state: "off") # what would refuse an unmerged one
      end
      expect(change).to have_attributes(state: "applied", merge_sha:, rename_left?: false)
      expect(lines(change.apply_run)).to include("Pull request #42 was merged on GitHub already, as ccccccc.")
      expect(playbooks.map(&:first)).to eq(%w[playbook.yml hostname.yml])
      expect(RootHold.count).to eq(0)
      expect(a_request(:put, %r{/pulls/42/merge})).not_to have_been_made
    end

    it "says which change holds a root, and goes on once it doesn't" do
      other = nil
      change = approved(proposed) do
        on_github!(merged: true)
        merge!(ChangeRequest.where(kind: "rename").last)
        other = ChangeRequest.new(root: "ci", kind: "move", title: "x", state: "failed", merge_sha: "f" * 40, target_path: "tf-config/tenants/ci/instance_x.tf", files: [], **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) }
        RootHold.take!(other, %w[ci])
      end
      expect(change).to have_attributes(state: "failed", plan_again?: true)
      expect(change.failure).to eq("Tenant ci is held by move ##{other.id} (x): resume or finish it first. Then try again")
      RootHold.release!(other)
      expect(planned_again(change)).to have_attributes(state: "applied", rename_left?: false)
    end

    # main's plan finds the new name before the console knows of the merge.
    def main_seen
      run = Run.create!(job_type: "plan", parameters: { "root" => "shop" }, root: "shop", state: "running", started_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
      Runs::InstanceSync.new(run:, tenant: "shop", plan: Struct.new(:instances).new([ Struct.new(:name, :ovf_path).new("shop-1", nil) ]), now: Time.current).call
      expect(web.reload.removed_at).to be_nil
      expect(Instance.where(name: "shop-1")).to be_empty
    end

    def closing(change)
      perform(Runs::PullCloseJob, Run.where(job_type: "pull_close").order(:id).last.id, change)
    end

    it "is asked about before a Reject, which is refused then; it goes on from the merge, at any commit" do
      change = proposed
      on_github!(merged: true, head: "9" * 40)
      merge!(change)
      hash = change.plan_hash
      expect(change.reject!(actor: operator)).to be_truthy
      expect(change.reload).to have_attributes(state: "waiting_for_approval", rejecting?: true, rename_refusal: "It is being rejected.")
      expect([ change.reject!(actor: operator), change.approve!(actor: operator, plan_hash: hash) ]).to eq([ false, false ])
      main_seen
      closing(change)
      expect(change.reload).to have_attributes(state: "failed", merge_sha:, plan_again?: true, rejecting?: false, failure: "Pull request #42 was merged on GitHub, so it can't be rejected. Try again to finish the rename.")
      expect(RootHold.where(change_request: change).count).to eq(3)
      expect(change.reject!(actor: operator)).to be(false)
      main_seen
      expect(AuditEvent.where(action: Audit::Actions::CHANGE_REJECTED)).to be_empty
      expect(planned_again(change)).to have_attributes(state: "applied", rename_left?: false)
      expect(web.reload).to have_attributes(name: "shop-1", removed_at: nil)
    end

    it "is rejected once GitHub has closed it, and waits as it was when GitHub can't say" do
      change = proposed
      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 500, body: "{}")
      change.reject!(actor: operator)
      closing(change)
      expect(change.reload).to have_attributes(state: "waiting_for_approval", rejecting?: false, failure: start_with("It wasn't rejected: "))
      on_github!(merged: false)
      stub_request(:patch, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: "{}")
      stub_request(:get, %r{/issues/42/comments}).to_return(status: 200, body: "[]")
      stub_request(:post, %r{/issues/42/comments}).to_return(status: 201, body: "{}")
      change.reject!(actor: operator)
      closing(change)
      expect(change.reload).to have_attributes(state: "rejected", ended_by_label: operator.email, failure: nil)
      expect(a_request(:post, %r{/issues/42/comments}).with(body: /was rejected in the console/)).to have_been_made
      expect(ChangeRequest.maybe_merged).to be_empty
    end

    it "says that a Reject came to nothing when its run never got to GitHub, and can be rejected again" do
      solid_queue_jobs_table
      SolidQueue::Job.connection.create_table(:solid_queue_failed_executions) { |t| t.bigint :job_id }
      SolidQueue::FailedExecution.reset_column_information
      change = proposed
      reject = -> { change.reload.reject!(actor: operator) && Run.where(job_type: "pull_close").order(:id).last }
      waits = ->(why) { expect(change.reload).to have_attributes(state: "waiting_for_approval", rejecting?: false, rename_refusal: nil, failure: "It wasn't rejected: #{why}") }

      lost = reject.call
      expect(ChangePage.new(change).status).to eq([ "run", "Rejecting" ])
      solid_queue_job(lost)
      Runs.recover_interrupted!
      expect(change.reload).to be_rejecting # its job waits its turn
      SolidQueue::Job.connection.execute("INSERT INTO solid_queue_failed_executions (job_id) SELECT id FROM solid_queue_jobs")
      expect(Runs.recover_interrupted!).to eq(1)
      waits.(lost.reload.failure_text)

      stopped = reject.call
      stopped.update_columns(state: "running", started_at: 1.hour.ago, heartbeat_at: 1.hour.ago)
      Runs.recover_interrupted!
      waits.(stopped.reload.failure_text)

      Integration.for("github_app").destroy!
      Runs::PullCloseJob.perform_now(reject.call.id)
      waits.("GitHub isn't set up in Settings, Integrations")
      expect(reject.call).to be_queued
    ensure
      SolidQueue::FailedExecution.connection.schema_cache.clear_data_source_cache!("solid_queue_failed_executions")
      SolidQueue::FailedExecution.reset_column_information
    end

    it "at another commit than the approved one stops there, and Try again finishes it" do
      change = approved(proposed) do
        on_github!(merged: true, head: "9" * 40)
        merge!(ChangeRequest.where(kind: "rename").last)
      end
      expect(change).to have_attributes(state: "failed", merge_sha:, rename_step: nil, failure: start_with("Pull request #42 was merged on GitHub at another commit than you approved."))
      expect(applied_roots).to be_empty
      expect(planned_again(change)).to have_attributes(state: "applied", rename_left?: false)
    end

    def swept
      stub_request(:get, %r{/repos/hostilecity/op-works/pulls\?}).to_return(status: 200, body: "[]", headers: { "Content-Type" => "application/json" })
      run = Runs.start!(job_type: "pull_reconcile", parameters: {}, actor: operator)
      Runs::PullReconcileJob.perform_now(run.id)
      run.reload
    end

    it "is found by Try again, after an apply that ended before the merge" do
      change = proposed
      allow_any_instance_of(Runs::RenameAnsible).to receive(:reach).and_raise(Runs::Failure.new("interrupted", "the worker stopped"))
      change = approved(change)
      expect(change).to have_attributes(state: "failed", merge_sha: nil, plan_again?: true)
      allow_any_instance_of(Runs::RenameAnsible).to receive(:reach).and_call_original
      on_github!(merged: true, head: "9" * 40)
      merge!(change)
      expect(planned_again(change)).to have_attributes(state: "applied", merge_sha:, rename_left?: false)
      expect(lines(Run.where(job_type: "propose").last)).to include("Pull request #42 was merged on GitHub, as ccccccc.")
    end

    it "is left to settle by hand when a later change of its file is open already" do
      change = proposed
      change.update_columns(state: "failed", failure: "x")
      ChangeRequest.new(root: "shop", kind: "request", title: "x", state: "waiting_for_approval", target_path: change.target_path, files: [], **ChangeRequest.requested_by(operator)).save!(validate: false)
      on_github!(merged: true)
      run = swept
      expect(run).to have_attributes(state: "failed", failure_reason: "error")
      expect(lines(run)).to include(a_string_including("Pull request #42 (change ##{change.id}): pull request #42 is merged on GitHub", "settle it by hand"))
      expect(change.reload).to have_attributes(state: "superseded", merge_sha: nil)
    end

    it "goes on without its holds when another change takes one just then: its apply takes them" do
      change = proposed
      allow(RootHold).to receive(:take!).and_raise(ActiveRecord::RecordNotUnique)
      expect(change.merged_on_github!(merge_sha, "")).to be(true)
      expect(change.reload).to have_attributes(state: "failed", merge_sha:, plan_again?: true, failure: "Pull request #42 was merged on GitHub. Try again to finish the rename.")
      expect(RootHold.count).to eq(0)
    end

    it "is found by the sweep when the rename failed here and its closing never got an answer" do
      change = proposed
      change.update_columns(state: "failed", failure: "x")
      main_seen
      on_github!(merged: true)
      expect(swept.state).to eq("succeeded")
      expect(change.reload).to have_attributes(state: "failed", merge_sha:, plan_again?: true)
    end

    it "isn't taken by a plan of main for another instance before the console knows" do
      proposed
      run = Run.create!(job_type: "plan", parameters: { "root" => "shop" }, root: "shop", state: "running", started_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
      found = Struct.new(:name, :ovf_path).new("shop-1", nil)
      Runs::InstanceSync.new(run:, tenant: "shop", plan: Struct.new(:instances).new([ found ]), now: Time.current).call
      expect(web.reload.removed_at).to be_nil
      expect(Instance.where(name: "shop-1")).to be_empty
    end
  end

  describe "a tunnel of its own" do
    let(:instance_services) { edge_services }
    let(:edge_services) { tunnel_services(route("app.example.net", "web-1")) }

    it "is reached at its own address, with its pinned key" do
      ansible = Runs::RenameAnsible.new(run: Runs.start!(job_type: "plan", parameters: { root: "shop" }, actor: operator), integrations: { "vsphere" => Integration.for("vsphere") }, credentials: { "vsphere" => "p", "vm_access" => "key" }, ssh_user: "engineer")
      main_file("tf-config/tenants/shop/instance_shop-1.tf", "x")
      addresses["shop-1"] = "10.27.192.3"
      ansible_answers("playbook", "shop-1-vm.example.net")
      workspace = Pathname(Dir.mktmpdir)
      FileUtils.mkdir_p(workspace.join("repo"))
      FileUtils.cp_r(fake.join("files/."), workspace.join("repo"))
      change = ChangeRequest.new(kind: "rename", root: "shop", renamed_from: "web-1", target_path: "tf-config/tenants/shop/instance_shop-1.tf")
      ansible.update_tunnel(change, RunLog.new(Run.last), workspace, "shop", "shop-1")
      expect(connections.sole).to include("ansible_host" => "10.27.192.3")
      expect(connections.sole["ansible_ssh_args"]).to include("StrictHostKeyChecking=yes", "HostKeyAlias=shop-1-vm.example.net")
    ensure
      FileUtils.rm_rf(workspace)
    end
  end

  describe "the steps recorded (CHANGE-STEPS)", :records_steps do
    it "are its own, the ones done earlier left out when it is tried again" do
      change = proposed
      fails("hostname", "shop-1-vm.example.net")
      change = approved(change)
      expect(steps_of(change)).to eq([ "final_checks done", "rename_instance done", "rename_rules done", "rename_hostnames done", "rename_hostname failed" ])
      ansible_answers("hostname", "shop-1-vm.example.net")
      expect(steps_of(retried(change))).to eq([ "final_checks done", "rename_hostname done" ])
    end
  end

  describe "the old name afterwards" do
    it "is free: the change that uses it leaves out the block of the rename, which Terraform would refuse beside it" do
      change = approved
      path = "tf-config/tenants/shop/instance_shop-1.tf"
      expect(fake.join("files", path).read).to include("moved {")
      job = Runs::ProposeJob.new
      again = ChangeRequest.create!(root: "shop", title: "Request web-1 in shop", files: [ { "write" => rename_values("web-1", "volumes" => []) } ], **ChangeRequest.requested_by(operator))
      log = RunLog.new(change.apply_run)
      job.send(:drop_moved_blocks!, again, fake.join("files"), log)
      expect(again.reload.unmoved_files).to match([ { "path" => path, "content" => a_string_including("module \"shop-1\"") } ])
      expect(again.unmoved_files.sole["content"]).not_to include("moved {")
      expect(again.paths).to include(path)
      expect(lines(change.apply_run).last).to eq("#{path} leaves out the block of a rename that is done, so its old name can be used again.")

      other = ChangeRequest.create!(root: "shop", title: "Request db-1 in shop", files: [ { "write" => rename_values("db-1", "volumes" => []) } ], **ChangeRequest.requested_by(operator))
      job.send(:drop_moved_blocks!, other, fake.join("files"), log)
      expect(other.reload.unmoved_files).to eq([])
    end
  end
end
