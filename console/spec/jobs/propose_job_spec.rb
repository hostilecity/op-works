require "rails_helper"

# The propose job (P2-APPROVE-APPLY, FR-S.2, FR-2.4): generated files on a branch, a pull request, and a plan of its head.
RSpec.describe Runs::ProposeJob do
  include_context "terraform stand-ins"

  let(:write) { { "write" => { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" } } }
  let!(:change) { ChangeRequest.propose!(root: "legacy/fleet", title: "Add stg-fleet", files: [ write ], actor: operator) }
  let(:run) { Run.find_by!(job_type: "propose") }
  before { plan_json(fleet_plan_with("stg-fleet", "create")) } # the change requests stg-fleet
  let!(:pull) do
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
  end

  it "writes the file on a branch from main, pushes it, opens the pull request and plans its head, then waits for approval" do
    fake.join("git").write(fake.join("git").read.sub(%(echo "pushed"), %(echo "pushed with $GIT_CONFIG_VALUE_0")))
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "succeeded", commit_sha: "b" * 40, summary: "2 to add, 1 to change, 0 to destroy.")
    plan = Runs::TerraformPlan.new(fleet_plan_with("stg-fleet", "create"))
    expect(change.reload).to have_attributes(state: "waiting_for_approval", pr_number: 42,
                                             base_sha: main_sha, head_sha: "b" * 40, plan_run: run, plan_hash: plan.fingerprint)

    verbs = tool_calls("git").map { _1["args"].first(2) }
    expect(verbs).to eq([ %w[clone --depth], %w[rev-parse --verify], %w[checkout -b], %w[add --], %w[commit -m], %w[rev-parse --verify], %w[push origin] ])
    expect(tool_calls("git", "checkout").sole["args"]).to eq([ "checkout", "-b", "console/change-#{change.id}" ])
    expect(tool_calls("git", "add").sole["args"]).to eq([ "add", "--", "tf-config/projects/fleet/instance_stg-fleet.tf" ])
    expect(tool_calls("git", "push").sole).to include("args" => [ "push", "origin", "HEAD:refs/heads/console/change-#{change.id}" ])
    expect(tool_calls("git", "push").sole["env"]["GIT_CONFIG_VALUE_0"]).to eq("AUTHORIZATION: basic #{Base64.strict_encode64("x-access-token:#{infrastructure_token('push')}")}")
    expect(tool_calls("git", "commit").sole["env"]).to include("GIT_AUTHOR_NAME" => "Homelab Cloud console", "GIT_COMMITTER_NAME" => "Homelab Cloud console")
    expect(tool_calls("git", "commit").sole["env"].keys.grep(/GIT_CONFIG_(KEY|VALUE)/)).to be_empty # a commit reaches no remote: no token
    # Each use's own token from the GitHub App, for the infrastructure repository alone: the clone's reads Contents; the
    # push and the pull request each have Contents and Pull requests, read and write (GITHUB-APP-REPLACES-TOKEN).
    expect(infrastructure_token_request("op-works", "contents" => "read")).to have_been_made.once
    expect(infrastructure_token_request("op-works", "contents" => "write", "pull_requests" => "write")).to have_been_made.twice
    expect(tool_calls("git", "clone").sole["env"]["GIT_CONFIG_VALUE_0"]).to eq("AUTHORIZATION: basic #{Base64.strict_encode64("x-access-token:#{infrastructure_token('clone')}")}")
    expect(lines(run)).to include("pushed with AUTHORIZATION: basic [github_header+github_app_token]") # masked as git sends it
    # Each token revoked once its use was over: the clone's and the push's after git, the pull request's after its call.
    expect(token_revocation("clone")).to have_been_made.once
    expect(token_revocation("push")).to have_been_made.twice
    terraform_plan = tool_calls("terraform", "plan").sole
    expect(terraform_plan["args"]).to include("-lock=false", "-out=plan.tfplan")
    expect(terraform_plan["dir"]).to end_with("/repo/tf-config/projects/fleet")
    expect(pull.with(body: hash_including("head" => "console/change-#{change.id}", "base" => "main", "title" => "Add stg-fleet"),
                     headers: { "Authorization" => "Bearer #{infrastructure_token('push')}" })).to have_been_made
    expect(lines(run).join("\n")).to include("Created tf-config/projects/fleet/instance_stg-fleet.tf", "Waiting for approval: https://github.com/hostilecity/op-works/pull/42")
    expect(lines(run).join("\n")).not_to include(*GithubAppSupport::INFRASTRUCTURE_USES.keys.map { infrastructure_token(_1) })
    expect(pull.with { |request| !request.body.include?(operator.email) }).to have_been_made # no address in a pull request (R88-5)
    expect(Instance.count).to eq(0) # a pull request's plan isn't main: instances keep what main's plans say
    expect(workspaces.children.reject { _1.basename.to_s == "plugins" }).to be_empty
  end

  # CONSOLE-SSH-KEY: derived by the worker, for a plan that makes or rebuilds an instance, and for no other.
  describe "the console's own key" do
    let(:owners) { "ssh-ed25519 #{'A' * 68} jane@example.com" }

    before do
      FileUtils.mkdir_p(fake.join("files/tf-config"))
      root = fake.join("files/tf-config/projects/fleet").tap(&:mkpath)
      root.join("variables.tf").write("variable \"admin_ssh_public_keys\" {\n  type = list(string)\n}\n")
      fake.join("files/tf-config/shared.tfvars").write("admin_ssh_public_keys = [\n  \"#{owners}\",\n]\n")
    end

    def given = tool_calls("terraform", "plan").sole["args"].grep(/admin_ssh_public_keys/)

    it "goes to Terraform beside git's, after its files, with the private one nowhere" do
      described_class.perform_now(run.id)
      expect(run.reload.state).to eq("succeeded"), lines(run).last
      expect(given).to eq([ "-var=admin_ssh_public_keys=#{[ owners, "#{public_key} homelab-console-worker" ].to_json}" ])
      args = tool_calls("terraform", "plan").sole["args"]
      expect(args.index(given.sole)).to be > args.rindex { _1.start_with?("-var-file=") }
      expect(change.reload.console_key).to eq(console_key)
      expect(change.plan_summary["rows"]).to include(hash_including("label" => "Console's SSH key", "value" => console_key))
      secret = VmAccessSupport.pair(:first).first.lines[1].strip
      expect([ calls.to_json, *lines(run), change.attributes.to_json ].join).not_to include(secret)
      expect(tool_calls("git", "add").sole["args"]).to eq([ "add", "--", "tf-config/projects/fleet/instance_stg-fleet.tf" ])
    end

    it "refuses an instance whose first boot doesn't get it" do
      json = fleet_plan_with("stg-fleet", "create")
      made = json["resource_changes"].find { _1["address"] == "module.stg-fleet.vsphere_virtual_machine.this" }.merge!("mode" => "managed", "type" => "vsphere_virtual_machine")
      made["change"]["after"] = { "extra_config" => { "guestinfo.userdata" => [ "- #{owners}" ].pack("m0") } }
      plan_json(json)
      described_class.perform_now(run.id)
      expect(change.reload).to have_attributes(state: "failed", failure: "the plan would make module.stg-fleet.vsphere_virtual_machine.this, which the console couldn't sign in to: its first boot doesn't get the console's " \
                                                                         "SSH key. Nothing was changed")
      expect(lines(run).join).not_to include([ "- #{owners}" ].pack("m0"))
    end

    it "goes to Plan again of the merged change, the same" do
      described_class.perform_now(run.id)
      change.reload.update_columns(state: "proposing", merge_sha: "c" * 40, merged_at: Time.current)
      run.update_columns(state: "queued")
      described_class.perform_now(run.id)
      expect(change.reload.state).to eq("waiting_for_approval"), lines(run).last
      plans = tool_calls("terraform", "plan").map { _1["args"].grep(/admin_ssh_public_keys/) }
      expect(plans.size).to eq(2)
      expect(plans.uniq.sole.sole).to include(owners, public_key)
    end

    it "is refused without Instance access, before anything is written, and when it can't be opened" do
      Integration.for("vm_access").destroy!
      described_class.perform_now(run.id)
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "refused")
      expect(change.reload.failure).to eq("Instance access isn't set up, so the console couldn't sign in to the instance: set it up in Settings, Integrations. Nothing was planned")
      expect(fake.join("calls")).not_to exist
      vm_access!.update_columns(credential_box: "nonsense")
      change.update_columns(state: "proposing")
      run.update_columns(state: "queued")
      described_class.perform_now(run.id)
      expect(change.reload.failure).to include("a saved credential can't be opened by this worker")
    end

    describe "another change in the same root" do
      before do
        fake.join("files/tf-config/projects/fleet/instance_stg-fleet.tf").write(Generated::InstanceFile.new(tenant: "legacy/fleet", **write["write"].symbolize_keys).content)
        change.update_columns(kind: "resize", files: [ { "write" => write["write"].merge("num_cpus" => 2) } ])
      end

      # web-1 is merged, and its apply failed: this plan has it too.
      def with_unmade!
        json = fleet_plan_with("stg-fleet", "update")
        json["resource_changes"].find { _1["address"] == "module.newbox.vsphere_virtual_machine.this" }.merge!("mode" => "managed", "type" => "vsphere_virtual_machine")
        plan_json(json)
      end

      it "gives an instance that is merged but not made yet the same key as its own change does" do
        with_unmade!
        described_class.perform_now(run.id)
        expect(run.reload.state).to eq("succeeded"), lines(run).last
        expect(given).to eq([ "-var=admin_ssh_public_keys=#{[ owners, "#{public_key} homelab-console-worker" ].to_json}" ])
        expect(change.reload.console_key).to be_nil # its own instance was made before
        secret = VmAccessSupport.pair(:first).first.lines[1].strip
        expect([ calls.to_json, *lines(run) ].join).not_to include(secret)
      end

      it "is refused when it would make one without the key, and goes on when it makes none" do
        Integration.for("vm_access").destroy!
        with_unmade!
        described_class.perform_now(run.id)
        expect(change.reload).to have_attributes(state: "failed", failure: "the plan would make module.newbox.vsphere_virtual_machine.this, which the console couldn't sign in to: set up Instance access in Settings, " \
                                                                           "Integrations. Nothing was changed")
        vm_access!.update_columns(credential_box: "nonsense")
        json = fleet_plan_with("stg-fleet", "update")
        json["resource_changes"].reject! { _1["module_address"] == "module.newbox" }
        plan_json(json)
        change.update_columns(state: "proposing", pr_number: nil, replan_head_sha: nil)
        run.update_columns(state: "queued")
        described_class.perform_now(run.id)
        expect(run.reload.state).to eq("succeeded"), lines(run).last
        expect(lines(run)).to include("The Instance access key can't be read, so no instance can be made: test it in Settings, Integrations.")
        expect(tool_calls("terraform", "plan").last["args"].grep(/admin_ssh_public_keys/)).to be_empty
      end
    end
  end

  # Only the worker asks, and Cloudflare's API, never DNS: the form's lookup made a resolver remember "no such name".
  it "refuses a requested instance whose DNS name Cloudflare has a record of already, in its own zone, saying what to do" do
    cloudflare_checked!("example.net", "example.org")
    change.update!(files: [ { "write" => write["write"].merge("dns_zone" => "example.org") } ])
    asked = stub_request(:get, "https://api.cloudflare.com/client/v4/zones/#{Digest::MD5.hexdigest('example.org')}/dns_records").with(query: hash_including("name" => "stg-fleet-vm.example.org"))
                                                                                                                   .to_return(status: 200, body: { result: [ { name: "stg-fleet-vm.example.org", type: "A" } ] }.to_json, headers: { "Content-Type" => "application/json" })
    described_class.perform_now(run.id)
    expect(asked).to have_been_requested
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "refused")
    expect(change.reload.failure).to include("stg-fleet-vm.example.org already has a DNS record in Cloudflare: remove it there, or choose another name, then request the instance again. Nothing was pushed")
    expect(tool_calls("git", "push")).to be_empty
    expect(pull).not_to have_been_made
  end

  # A failed request holds no name (HOSTNAME-FIELD), and a record may have been made since its pull request opened.
  it "asks again for a requested instance's names on Plan again, plans nothing once they are taken, and goes on when they are free" do
    stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42")
      .to_return(status: 200, body: { state: "open", merged: false, mergeable: true, base: { ref: "main" }, head: { sha: "b" * 40, ref: change.branch, repo: { full_name: "hostilecity/op-works" } } }.to_json, headers: { "Content-Type" => "application/json" })
    change.update_columns(state: "failed", pr_number: 42, replan_head_sha: "b" * 40)
    again = lambda do
      expect(change.reload.plan_again!(actor: operator)).to be(true)
      described_class.perform_now(Run.where(job_type: "propose").last.id)
      change.reload
    end
    answer("head", "b" * 40) # the branch, as pushed
    lookup = %r{/dns_records\?name=stg-fleet-vm\.example\.net\z}
    stub_request(:get, lookup).to_return(status: 200, body: { result: [ { name: "stg-fleet-vm.example.net", type: "A" } ] }.to_json, headers: { "Content-Type" => "application/json" })
    expect(again.()).to have_attributes(state: "failed", replan?: true, failure: "stg-fleet-vm.example.net already has a DNS record in Cloudflare: remove it there, then try again, or reject this change and choose another name. Nothing was planned")
    # Taken after Plan again was pressed, before the worker came to it.
    stub_request(:get, lookup).to_return(status: 200, body: { result: [] }.to_json, headers: { "Content-Type" => "application/json" })
    expect(change.plan_again!(actor: operator)).to be(true)
    web = Instance.create!(tenant: "legacy/fleet", name: "web", address: "module.web", in_git: true, in_state: true, dns_name: "stg-fleet-vm.example.net")
    described_class.perform_now(Run.where(job_type: "propose").last.id)
    expect(change.reload.failure).to eq("stg-fleet-vm.example.net is web's DNS name: reject this change, then ask for it with another name. Nothing was planned")
    expect(tool_calls("terraform", "plan")).to be_empty
    web.update!(dns_name: "web.example.net")
    expect(again.()).to have_attributes(state: "waiting_for_approval", head_sha: "b" * 40)
  end

  it "says what to do when Cloudflare can't be asked: its last test failed since, or it doesn't answer" do
    ask = lambda do
      change.update_columns(state: "proposing", failure: nil)
      described_class.perform_now(Run.create!(job_type: "propose", parameters: run.parameters, root: run.root, **Run.starter_columns(operator)).id)
      change.reload.failure
    end
    lookup = stub_request(:get, %r{\Ahttps://api\.cloudflare\.com/client/v4/zones/\h{32}/dns_records\?name=})
    lookup.to_return(status: 500, body: "{}")
    expect(ask.()).to eq("Cloudflare didn't answer the record lookup for stg-fleet-vm.example.net (HTTP 500): nothing was pushed. Wait a moment, then request the instance again")
    lookup.to_timeout
    expect(ask.()).to end_with(": nothing was pushed. Wait a moment, then request the instance again")
    cloudflare_checked!("example.net", state: "failed")
    expect(ask.()).to eq("Cloudflare hasn't passed its last test, so stg-fleet-vm.example.net can't be looked up there: nothing was pushed. Test it in Settings, Integrations, then request the instance again")
    cloudflare_checked!("example.org")
    expect(ask.()).to eq("example.net isn't a zone the Cloudflare token can edit: nothing was pushed")
    expect(tool_calls("git", "push")).to be_empty
  end

  it "pushes nothing and opens no pull request when GitHub won't mint the push's token, as for an app without Contents write" do
    tokens = "https://api.github.com/app/installations/#{GithubAppSupport::INFRASTRUCTURE_INSTALLATION}/access_tokens"
    stub_request(:post, tokens).with(body: hash_including("permissions" => { "contents" => "write", "pull_requests" => "write" }))
                               .to_return(status: 422, body: { message: "The permissions requested are not granted to this installation." }.to_json)
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "error")
    expect(lines(run).last).to eq("Failed: GitHub wouldn't mint an installation token for hostilecity/op-works (HTTP 422: The permissions requested are not granted to this installation.)")
    expect(tool_calls("git", "clone")).to be_present
    expect(tool_calls("git", "push")).to be_empty
    expect(pull).not_to have_been_requested
  end

  it "fails the change, writing nothing, when the file was edited by hand or the console didn't generate it" do
    FileUtils.mkdir_p(fake.join("files/tf-config/projects/fleet"))
    fake.join("files/tf-config/projects/fleet/instance_stg-fleet.tf").write("# hand-written\nmodule \"stg-fleet\" {}\n")
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(state: "failed", failure_reason: "refused")
    expect(change.reload).to have_attributes(state: "failed", failure: include("wasn't generated by the console"))
    expect(lines(run).join("\n")).to include("+# hand-written")
    expect(tool_calls("git", "push")).to be_empty
    expect(pull).not_to have_been_made
  end

  it "refuses a plan that destroys a protected instance, before anything can be approved" do
    Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, protected: true)
    json = fleet_plan_with("stg-fleet", "create")
    json["resource_changes"] << { "address" => "module.sandbox.vsphere_virtual_machine.this", "module_address" => "module.sandbox", "mode" => "managed",
                                  "type" => "vsphere_virtual_machine", "change" => { "actions" => %w[delete create], "before" => {}, "after" => {} } }
    plan_json(json)
    described_class.perform_now(run.id)
    expect(run.reload.failure_reason).to eq("refused")
    expect(change.reload).to have_attributes(state: "failed", failure: "the plan would destroy sandbox, which is protected: nothing was changed", plan_hash: nil)
  end

  it "refuses a plan that destroys the console's own instance, though someone took its protection off" do
    Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, protected: false)
    json = fleet_plan_with("stg-fleet", "create")
    json["resource_changes"] << { "address" => "module.sandbox.vsphere_virtual_machine.this", "module_address" => "module.sandbox", "mode" => "managed",
                                  "type" => "vsphere_virtual_machine", "change" => { "actions" => %w[delete], "before" => {}, "after" => nil } }
    plan_json(json)
    allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(console_vm: { tenant: "legacy/fleet", name: "sandbox" }))
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "failed", failure: "the plan would destroy sandbox, which runs this console: nothing was applied", plan_hash: nil)
  end

  it "refuses a plan that powers off the console's own instance, whatever the change is for" do
    json = fleet_plan_with("stg-fleet", "create")
    json["resource_changes"] << { "address" => "module.sandbox.vsphere_virtual_machine.this", "module_address" => "module.sandbox", "mode" => "managed",
                                  "type" => "vsphere_virtual_machine", "change" => { "actions" => %w[update], "before" => { "name" => "sandbox", "num_cpus" => 1 }, "after" => { "name" => "sandbox", "num_cpus" => 2 } } }
    plan_json(json)
    allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(console_vm: { tenant: "legacy/fleet", name: "sandbox" }))
    described_class.perform_now(run.id)
    expect(run.reload.failure_reason).to eq("refused")
    expect(change.reload).to have_attributes(state: "failed", failure: "the plan would power off sandbox, which runs this console: nothing was applied", plan_hash: nil)
  end

  it "refuses a plan that changes any VM's disks beyond growing one, whatever the change is for (VM-ONE-SHAPE)" do
    json = fleet_plan_with("stg-fleet", "create")
    json["resource_changes"] << { "address" => "module.sandbox.vsphere_virtual_machine.this", "module_address" => "module.sandbox", "mode" => "managed",
                                  "type" => "vsphere_virtual_machine", "change" => { "actions" => %w[update], "before" => { "disk" => [ { "label" => "Hard disk 1", "size" => 20 } ] },
                                                                                       "after" => { "disk" => [ { "label" => "<deleted>", "size" => 20 }, { "label" => "disk0", "size" => 20 } ] } } }
    plan_json(json)
    described_class.perform_now(run.id)
    expect(run.reload.failure_reason).to eq("refused")
    expect(change.reload).to have_attributes(state: "failed", plan_hash: nil,
                                             failure: "The plan would change sandbox's disks beyond growing Hard disk 1 (1 disk before, 2 after): refused. Nothing was changed.")
  end

  it "fails the change when GitHub won't open the pull request, saying why without the token" do
    stub_request(:get, %r{/repos/hostilecity/op-works/pulls\?}).to_return(status: 200, body: "[]") # none from its branch either
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(status: 422, body: { message: "A pull request already exists" }.to_json)
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "failed", failure: "GitHub wouldn't open the pull request (HTTP 422: A pull request already exists)")
    expect(fake.join("calls").read).not_to include('"tool":"terraform"')
  end

  # CHANGE-PAGE: made on the worker from the plan the approval binds to, and stored with it.
  it "stores what the plan does in the update that sets its fingerprint, and replaces it whole with the next plan's" do
    described_class.perform_now(run.id)
    first = change.reload.plan_summary
    expect(first).to include("plan_hash" => change.plan_hash, "complete" => false)
    expect(first["also"].map { _1["address"] }).to include("module.sandbox.vsphere_virtual_machine.this")

    change.update!(state: "failed", merge_sha: "c" * 40)
    change.plan_again!(actor: operator)
    json = fleet_plan_with("stg-fleet", "create")
    json["resource_changes"].reject! { _1["module_address"] == "module.sandbox" }
    json["resource_changes"] << { "address" => "module.x.odd_thing.this", "module_address" => "module.x", "mode" => "managed", "type" => "odd_thing",
                                  "change" => { "actions" => %w[update], "before" => { "token" => "old-secret-value" }, "after" => { "token" => "new-secret-value" }, "after_sensitive" => { "token" => true } } }
    plan_json(json)
    described_class.perform_now(Run.where(job_type: "propose").last.id)
    second = change.reload.plan_summary
    expect(change.plan_hash).not_to eq(first["plan_hash"])
    expect(second["plan_hash"]).to eq(change.plan_hash)
    expect(second["also"].map { _1["address"] }).to include("module.x.odd_thing.this")
    expect(second["also"].map { _1["address"] }).not_to include("module.sandbox.vsphere_virtual_machine.this")
    expect([ second.to_json, *RunLogLine.pluck(:text) ].join).not_to include("secret-value")
  end

  it "says which services a request installs, from the services file in the commit it planned" do
    change.update!(state: "rejected")
    catalog = StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: main_sha) && StoredCatalog.catalog
    FileUtils.mkdir_p(fake.join("files/ansible"))
    FileUtils.cp_r(Rails.root.join("../ansible/roles"), fake.join("files/ansible"))
    other = ChangeRequest.propose!(root: "legacy/fleet", title: "Request stg-fleet", files: [ write, { "services" => { "name" => "stg-fleet", "services" => { "docker" => {} } } } ], actor: operator)
    described_class.perform_now(Run.where(job_type: "propose").last.id)
    expect(other.reload.state).to eq("waiting_for_approval")
    expect(other.plan_facts["rows"]).to include("label" => "Installs", "value" => catalog.fetch("docker").title)
  end

  it "waits for approval with no summary, and logs nothing of the plan, when one can't be made" do
    allow(Runs::ChangeSummary).to receive(:for).and_raise(KeyError, "key not found in {token: s3cret}")
    allow(Rails.error).to receive(:unexpected)
    described_class.perform_now(run.id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", plan_hash: be_present, plan_summary: nil)
    expect(Rails.error).to have_received(:unexpected).with(start_with("change ##{change.id}'s summary couldn't be made: KeyError at "), source: "runs")
    expect(lines(run).join).not_to include("s3cret")
  end

  it "reports what went wrong with a summary without the error itself, whose message may quote the plan" do
    allow(Runs::ChangeSummary).to receive(:for).and_raise(KeyError, "key not found in {token: s3cret}")
    reported = nil
    allow(Rails.error).to receive(:unexpected) { |message, **| reported = [ message, $! ] }
    described_class.perform_now(run.id)
    expect(reported.first).to include("KeyError at ")
    expect(reported.last).to be_nil # nothing is being rescued, so nothing becomes its cause
  end

  it "plans main again for a change merged but not applied" do
    described_class.perform_now(run.id)
    change.update!(state: "failed", merge_sha: "c" * 40)
    change.plan_again!(actor: operator)
    again = Run.where(job_type: "propose").last
    FileUtils.rm(fake.join("calls"))
    answer("head", "d" * 40)
    described_class.perform_now(again.id)
    expect(change.reload).to have_attributes(state: "waiting_for_approval", head_sha: "d" * 40, base_sha: nil, plan_run: again)
    expect(tool_calls("git").map { _1["args"].first }).to eq(%w[clone rev-parse])
    expect(lines(again).last).to include("Main, with the change merged, waits for approval.")
  end

  it "asks GitHub, on Plan again, whether a change whose apply stopped around the merge was merged (review R88-2)" do
    described_class.perform_now(run.id)
    change.update!(state: "failed", approved_head_sha: "b" * 40, approved_at: Time.current)
    pull_state = stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42")
      .to_return(status: 200, body: { merged: true, head: { sha: "b" * 40 }, merge_commit_sha: "c" * 40 }.to_json)
    change.plan_again!(actor: operator)
    described_class.perform_now(Run.where(job_type: "propose").last.id)
    expect(pull_state).to have_been_made
    expect(change.reload).to have_attributes(state: "waiting_for_approval", merge_sha: "c" * 40)

    change.update!(state: "applied")
    other = ChangeRequest.propose!(root: "legacy/fleet", title: "Again", files: [ write ], actor: operator)
    other.update!(state: "failed", pr_number: 43, approved_head_sha: "b" * 40, approved_at: Time.current)
    stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/43").to_return(status: 200, body: { merged: false, head: { sha: "b" * 40 } }.to_json)
    other.plan_again!(actor: operator)
    described_class.perform_now(Run.where(job_type: "propose").last.id)
    expect(other.reload).to have_attributes(state: "failed", failure: "pull request #43 wasn't merged: the console closes it; make a new request",
                                            approved_at: nil, approved_head_sha: nil, plan_again?: false) # for good (CHANGE-PR-CLEANUP)
    expect(Run.where(job_type: "pull_close").last.parameters).to eq("change_request" => other.id)
  end

  it "plans a requested VM with no fleet agent token, and requests only new files (review R89-6, FLEET-AGENT-SERVICE)" do
    change.update!(state: "rejected") # the let!'s change for the same file
    requested = { "write" => write["write"].merge("name" => "stg-fleet", "image_ovf" => "/rails/storage/images/d.ova") }
    other = ChangeRequest.propose!(root: "legacy/fleet", title: "Request stg-fleet", files: [ requested ], actor: operator)
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(status: 201, body: { number: 43, html_url: "x" }.to_json)
    FileUtils.rm_f(fake.join("calls"))
    described_class.perform_now(Run.where(job_type: "propose").last.id)
    expect(other.reload.state).to eq("waiting_for_approval")
    expect(tool_calls("terraform", "plan").sole["env"].keys.grep(/fleet/i)).to be_empty

    existing = Generated::InstanceFile.new(tenant: "legacy/fleet", name: "stg-two", num_cpus: 1, memory_mb: 2048, disk_gb: 40, guest_id: "debian11_64Guest", dns_zone: "example.net", image_ovf: "/rails/storage/images/d.ova")
    FileUtils.mkdir_p(fake.join("files/tf-config/projects/fleet"))
    fake.join("files", existing.path).write(existing.content) # the console's own file, already on main
    again = ChangeRequest.propose!(root: "legacy/fleet", title: "Request stg-two", files: [ { "write" => requested["write"].merge("name" => "stg-two") } ], actor: operator)
    described_class.perform_now(Run.where(job_type: "propose").last.id)
    expect(again.reload).to have_attributes(state: "failed", failure: "tf-config/projects/fleet/instance_stg-two.tf is already on main: stg-two exists or was requested before")
  end

  # VOLUME-DISKS part 4: a request's attached volumes leave their retired instances' volumes files in the same change,
  # each written again from main's.
  it "requests an instance with volumes attached, writing each volumes file they leave from main's" do
    change.update!(state: "rejected")
    uploads = { "name" => "uploads", "size_gb" => 20, "path" => "volumes/web-old/uploads.vmdk" }
    media = { "name" => "media", "size_gb" => 5, "path" => "volumes/web-old/media.vmdk" }
    scratch = { "name" => "scratch", "size_gb" => 3, "path" => "volumes/lab-3/scratch.vmdk" }
    web_old = Generated::VolumesFile.new(tenant: "legacy/fleet", name: "web-old", volumes: [ uploads, media ])
    lab = Generated::VolumesFile.new(tenant: "legacy/fleet", name: "lab-3", volumes: [ scratch ])
    FileUtils.mkdir_p(fake.join("files/tf-config/projects/fleet"))
    [ web_old, lab ].each { fake.join("files", _1.path).write(_1.content) }
    plan_json(fleet_plan_with("web-2", "create"))
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(status: 201, body: { number: 43, html_url: "x" }.to_json)
    requested = { "write" => write["write"].merge("name" => "web-2", "disk_uuid" => true, "volumes" => [ uploads.merge("unit" => 1), scratch.merge("unit" => 2) ]) }
    propose = lambda do |files|
      proposed = ChangeRequest.propose!(root: "legacy/fleet", title: "Request web-2", files:, actor: operator)
      described_class.perform_now(Run.where(job_type: "propose").last.id)
      proposed.reload.tap { _1.update!(state: "rejected") if _1.waiting_for_approval? }
    end
    leaving = lambda do |lab_left: [], web_left: [ media ]|
      [ { "volumes" => { "name" => "lab-3", "volumes" => lab_left, "attaches" => [ scratch["path"] ] } },
        { "volumes" => { "name" => "web-old", "volumes" => web_left, "attaches" => [ uploads["path"] ] } } ]
    end
    done = propose.([ requested, *leaving.() ])
    expect(done).to have_attributes(state: "rejected", failure: nil)
    expect(done.files.drop(1)).to eq(leaving.())
    log = lines(Run.where(job_type: "propose").last).join("\n")
    expect(log).to include("Created tf-config/projects/fleet/instance_web-2.tf", "Deleted #{lab.path}", "Updated #{web_old.path}", "#{web_old.path} is written from main's files: volumes/web-old/media.vmdk.")
    # Each attached volume's size is main's.
    fake.join("files", lab.path).write(Generated::VolumesFile.new(tenant: "legacy/fleet", name: "lab-3", volumes: [ scratch.merge("size_gb" => 9) ]).content)
    resized = propose.([ requested, *leaving.() ])
    expect(resized.files.first.dig("write", "volumes").map { _1["size_gb"] }).to eq([ 20, 9 ])
    expect(lines(Run.where(job_type: "propose").last)).to include("volumes/lab-3/scratch.vmdk is 9 GB on main, not 3 GB: its size is main's.")
    # Whether Terraform makes its folder too: another value than main's would replace it.
    fake.join("files", lab.path).write(Generated::VolumesFile.new(tenant: "legacy/fleet", name: "lab-3", volumes: [ scratch.merge("create_directories" => false) ]).content)
    expect(propose.([ requested, *leaving.() ]).files.first.dig("write", "volumes")).to eq([ uploads.merge("unit" => 1), scratch.merge("unit" => 2, "create_directories" => false) ])
    # Main's file holds a volume the console doesn't know of.
    unknown = propose.([ requested, *leaving.(web_left: []) ])
    expect(unknown.failure).to eq("#{web_old.path} on main holds volumes/web-old/media.vmdk, which the console doesn't know of: refresh, then request again. Nothing was pushed")
    # Main's file holds some but not all of what the request takes from it.
    both = requested.deep_dup.tap { _1["write"]["volumes"] << media.merge("unit" => 3) }
    fake.join("files", web_old.path).write(Generated::VolumesFile.new(tenant: "legacy/fleet", name: "web-old", volumes: [ uploads ]).content)
    some = propose.([ both, leaving.().first, { "volumes" => { "name" => "web-old", "volumes" => [], "attaches" => [ media["path"], uploads["path"] ] } } ])
    expect(some.failure).to eq("#{web_old.path} on main doesn't hold volumes/web-old/media.vmdk, which this request attaches: nothing was pushed")
    # A volumes file edited by hand on main.
    fake.join("files", web_old.path).write(web_old.content.sub("size               = 20", "size = 20"))
    expect(propose.([ requested, *leaving.() ]).failure).to eq("#{web_old.path} isn't on main as the console wrote it: nothing was pushed")
    fake.join("files", lab.path).delete
    gone = propose.([ requested, *leaving.() ])
    expect(gone.failure).to eq("#{lab.path} on main doesn't hold volumes/lab-3/scratch.vmdk, which this request attaches: nothing was pushed")
  end

  it "attaches a volume: the instance's file takes its declaration from its volumes file, which goes with its last; a retire writes it (VOLUME-DISKS)" do
    described_class.perform_now(run.id)
    change.update!(state: "applied")
    values = write["write"]
    instance_file = Generated::InstanceFile.new(tenant: "legacy/fleet", **values.symbolize_keys)
    old = { "name" => "data", "size_gb" => 5, "path" => "volumes/old/data.vmdk" }
    held = Generated::VolumesFile.new(tenant: "legacy/fleet", name: "old", volumes: [ old ])
    FileUtils.mkdir_p(fake.join("files/tf-config/projects/fleet"))
    fake.join("files", instance_file.path).write(instance_file.content)
    fake.join("files", held.path).write(held.content)
    plan_json(fleet_plan_with("stg-fleet", "update"))
    propose = lambda do |kind, files|
      proposed = ChangeRequest.propose!(root: "legacy/fleet", title: kind, files:, actor: operator, kind:)
      described_class.perform_now(Run.where(job_type: "propose").last.id)
      proposed.reload.tap { _1.update!(state: "rejected") if _1.waiting_for_approval? }
    end
    attached = { "write" => values.merge("disk_uuid" => true, "volumes" => [ old.merge("unit" => 1) ]) }
    expect(propose.("volume_attach", [ attached, { "volumes" => { "name" => "old", "volumes" => [] } } ])).to have_attributes(state: "rejected", failure: nil)
    expect(tool_calls("git", "add").last["args"]).to eq([ "add", "--", instance_file.path, held.path ])
    expect(lines(Run.where(job_type: "propose").last).join("\n")).to include("Updated #{instance_file.path}", "Deleted #{held.path}")
    # An Add of a file another file still declares: refused, as Terraform would.
    expect(propose.("volume_add", [ attached ]).failure).to eq("A name this file declares for stg-fleet is already declared in #{held.path}: pick another name.")
    fake.join("files", instance_file.path).write(Generated::InstanceFile.new(tenant: "legacy/fleet", **attached["write"].symbolize_keys).content)
    expect(propose.("volume_add", [ attached ]).failure).to eq("main already has this volume on stg-fleet: nothing to add")
    expect(propose.("volume_attach", [ attached, { "volumes" => { "name" => "old", "volumes" => [] } } ]).failure).to eq("main already has this volume on stg-fleet: nothing to attach")
    # Whether Terraform makes its folder is main's to say: another value would replace the volume.
    fake.join("files", instance_file.path).write(instance_file.content)
    made = Generated::VolumesFile.new(tenant: "legacy/fleet", name: "old", volumes: [ old.merge("create_directories" => false) ])
    fake.join("files", held.path).write(made.content)
    expect(propose.("volume_attach", [ attached, { "volumes" => { "name" => "old", "volumes" => [] } } ]).files.first.dig("write", "volumes")).to eq([ old.merge("create_directories" => false, "unit" => 1) ])
    # The volumes file is written from main's, not from what the console recorded: here main's holds one more volume.
    logs = { "name" => "logs", "size_gb" => 2, "path" => "volumes/old/logs.vmdk" }
    fake.join("files", held.path).write(Generated::VolumesFile.new(tenant: "legacy/fleet", name: "old", volumes: [ old, logs ]).content)
    fake.join("files", instance_file.path).write(instance_file.content)
    rebuilt = propose.("volume_attach", [ attached, { "volumes" => { "name" => "old", "volumes" => [] } } ])
    expect(rebuilt).to have_attributes(state: "rejected", failure: nil)
    expect(rebuilt.files.last).to eq("volumes" => { "name" => "old", "volumes" => [ logs ] })
    expect(lines(Run.where(job_type: "propose").last)).to include("#{held.path} is written from main's files: volumes/old/logs.vmdk.")
    # A retire: main's volumes file of its name, if any, and the volumes main's instance file declares.
    fake.join("files", held.path).write(Generated::VolumesFile.new(tenant: "legacy/fleet", name: "old", volumes: [ logs ]).content)
    fake.join("files", instance_file.path).write(Generated::InstanceFile.new(tenant: "legacy/fleet", **attached["write"].symbolize_keys).content)
    kept = Generated::VolumesFile.new(tenant: "legacy/fleet", name: "stg-fleet", volumes: [ { "name" => "cache", "size_gb" => 1, "path" => "volumes/stg-fleet/cache.vmdk" } ])
    fake.join("files", kept.path).write(kept.content)
    plan_json(fleet_plan_with("stg-fleet", "delete"))
    retired = propose.("retire", [ { "delete" => instance_file.path }, { "volumes" => { "name" => "stg-fleet", "volumes" => [ old.merge("path" => "volumes/stg-fleet/data.vmdk") ] } } ])
    expect(retired).to have_attributes(state: "rejected", failure: nil)
    expect(retired.files.last["volumes"]["volumes"]).to eq([ old, kept.volumes.first ])
    expect(lines(Run.where(job_type: "propose").last).join("\n")).to include("Updated #{kept.path}")
    fake.join("files", kept.path).write(kept.content.sub("size               = 1", "size = 1"))
    expect(propose.("retire", [ { "delete" => instance_file.path }, { "volumes" => { "name" => "stg-fleet", "volumes" => [ old ] } } ]).failure).to eq("#{kept.path} isn't on main as the console wrote it: nothing was pushed")
    fake.join("files", kept.path).delete
    fake.join("files", instance_file.path).write(instance_file.content) # no volume on main after all: no volumes file
    dropped = propose.("retire", [ { "delete" => instance_file.path }, { "volumes" => { "name" => "stg-fleet", "volumes" => [ old ] } } ])
    expect(dropped.files).to eq([ { "delete" => instance_file.path } ])
    # A volume on main the console hadn't recorded: the retire keeps it all the same.
    fake.join("files", instance_file.path).write(Generated::InstanceFile.new(tenant: "legacy/fleet", **attached["write"].symbolize_keys).content)
    added = propose.("retire", [ { "delete" => instance_file.path } ])
    expect(added.files).to eq([ { "delete" => instance_file.path }, { "volumes" => { "name" => "stg-fleet", "volumes" => [ old ] } } ])
    # A link where a volumes file would be is refused, never read as absent; so is an Attach of a volume main's file lacks.
    File.symlink(fake.join("files", held.path), fake.join("files", kept.path))
    expect(propose.("retire", [ { "delete" => instance_file.path } ]).failure).to eq("#{kept.path} on main isn't a regular file: nothing was pushed")
    fake.join("files", kept.path).delete
    plan_json(fleet_plan_with("stg-fleet", "update"))
    fake.join("files", instance_file.path).write(instance_file.content)
    expect(propose.("volume_attach", [ attached, { "volumes" => { "name" => "old", "volumes" => [] } } ]).failure)
      .to eq("#{held.path} on main doesn't hold the volume this change attaches: nothing was pushed")
    fake.join("files", instance_file.path).delete
    gone = propose.("volume_add", [ { "write" => values.merge("disk_uuid" => true, "volumes" => [ old.merge("unit" => 1, "path" => "volumes/stg-fleet/data.vmdk") ]) } ])
    expect(gone.failure).to eq("#{instance_file.path} isn't on main: stg-fleet was retired or never created")
    fake.join("files", held.path).write(held.content)
    expect(propose.("volume_attach", [ attached, { "volumes" => { "name" => "old", "volumes" => [] } } ]).failure).to eq("#{instance_file.path} isn't on main: the volume or stg-fleet is gone")
  end

  # Left behind, its services file would configure an instance that doesn't exist, and Console CI would refuse the retire.
  it "retires an instance with its services file, as main has it, before its volumes file" do
    described_class.perform_now(run.id)
    change.update!(state: "applied")
    volume = { "name" => "data", "size_gb" => 5, "path" => "volumes/stg-fleet/data.vmdk" }
    file = Generated::InstanceFile.new(tenant: "legacy/fleet", **write["write"].merge("disk_uuid" => true, "volumes" => [ volume.merge("unit" => 1) ]).symbolize_keys)
    services = "tf-config/projects/fleet/instance_stg-fleet.services.yml"
    FileUtils.mkdir_p(fake.join("files/tf-config/projects/fleet"))
    fake.join("files", file.path).write(file.content)
    plan_json(fleet_plan_with("stg-fleet", "delete"))
    retire = lambda do |files = [ { "delete" => file.path } ]|
      proposed = ChangeRequest.propose!(root: "legacy/fleet", title: "Retire stg-fleet", files:, actor: operator, kind: "retire")
      described_class.perform_now(Run.where(job_type: "propose").last.id)
      proposed.reload.tap { _1.update!(state: "rejected") if _1.waiting_for_approval? }
    end
    kept = { "volumes" => { "name" => "stg-fleet", "volumes" => [ volume ] } }

    fake.join("files", services).write(Generated::Header.wrap("fleet_agent:\n  version: 0.1.1\n"))
    expect(retire.()).to have_attributes(failure: nil, files: [ { "delete" => file.path }, { "delete" => services }, kept ])
    expect(tool_calls("git", "add").last["args"].first(4)).to eq([ "add", "--", file.path, services ])
    expect(lines(Run.where(job_type: "propose").last)).to include("Deleted #{services}")

    # One edited by hand, or a link, is refused, with nothing pushed.
    pushes = tool_calls("git", "push").size
    fake.join("files", services).write("fleet_agent: {}\n")
    expect(retire.().failure).to include(services)
    fake.join("files", services).delete
    File.symlink("/etc/hostname", fake.join("files", services))
    expect(retire.().failure).to eq("#{services} is not a regular file.")
    fake.join("files", services).delete
    expect(tool_calls("git", "push").size).to eq(pushes)

    # Gone from main since the change was made: nothing of it to delete.
    expect(retire.([ { "delete" => file.path }, { "delete" => services } ])).to have_attributes(failure: nil, files: [ { "delete" => file.path }, kept ])
  end

  it "resizes only a file on main with new values, and retires only a file on main (P2-RESIZE-RETIRE)" do
    described_class.perform_now(run.id) # stg-fleet: requested, then written to the fake main below
    change.update!(state: "applied")
    file = change.file_operations.sole.last
    FileUtils.mkdir_p(fake.join("files/tf-config/projects/fleet"))
    propose = lambda do |kind, files|
      proposed = ChangeRequest.propose!(root: "legacy/fleet", title: kind, files:, actor: operator, kind:)
      described_class.perform_now(Run.where(job_type: "propose").last.id)
      proposed.reload.tap { _1.update!(state: "rejected") if _1.waiting_for_approval? } # one pending change per file
    end
    grow = [ { "write" => write["write"].merge("disk_gb" => 60) } ]

    expect(propose.("resize", grow).failure).to eq("tf-config/projects/fleet/instance_stg-fleet.tf isn't on main: stg-fleet was retired or never created")
    fake.join("files", file.path).write(file.content)
    expect(propose.("resize", [ write ]).failure).to eq("tf-config/projects/fleet/instance_stg-fleet.tf already has this size on main: nothing to resize")

    plan_json(fleet_plan_with("stg-fleet", "replace")) # a resize never destroys the VM (review R91-2)
    # The disk check, before the kind's (VM-ONE-SHAPE).
    expect(propose.("resize", grow).failure).to eq("The plan would replace stg-fleet, deleting its disks: refused. Nothing was changed.")
    plan_json(fleet_plan_with("stg-fleet", "update"))
    expect(propose.("resize", grow)).to have_attributes(state: "rejected", failure: nil, needs_power_off: true)
    expect(lines(Run.where(job_type: "propose").last).join("\n")).to include("Updated tf-config/projects/fleet/instance_stg-fleet.tf")

    expect(propose.("retire", [ { "delete" => file.path } ]).failure).to eq("the plan would update module.stg-fleet, which a retire never does: nothing was changed")
    plan_json(fleet_plan_with("stg-fleet", "delete"))
    expect(propose.("retire", [ { "delete" => file.path } ])).to have_attributes(state: "rejected", failure: nil)
    # A retire that would delete a volume's file is refused by the disk check (VOLUME-DISKS), whatever its kind allows.
    with_volume = fleet_plan_with("stg-fleet", "delete")
    with_volume["resource_changes"] << { "address" => "vsphere_virtual_disk.stg-fleet_data", "mode" => "managed", "type" => "vsphere_virtual_disk",
                                         "change" => { "actions" => %w[delete], "before" => { "vmdk_path" => "volumes/stg-fleet/data.vmdk", "size" => 10 }, "after" => nil } }
    plan_json(with_volume)
    expect(propose.("retire", [ { "delete" => file.path } ]).failure).to eq("The plan would delete volume volumes/stg-fleet/data.vmdk, which this change doesn't ask for: refused. Nothing was changed.")
    fake.join("files", file.path).delete
    expect(propose.("retire", [ { "delete" => file.path } ]).failure).to eq("tf-config/projects/fleet/instance_stg-fleet.tf isn't on main: stg-fleet was already retired")
  end

  it "refuses a request whose plan wouldn't create its VM" do
    plan_json(JSON.parse(file_fixture("plan_fleet.json").read)) # no stg-fleet in it
    described_class.perform_now(run.id)
    expect(change.reload.failure).to eq("the plan would not touch module.stg-fleet, which a request never does: nothing was changed")
  end
end
