require "rails_helper"

# Cloudflare Tunnel's changes (CLOUDFLARE-TUNNEL-SERVICE, FR-6.8): a services change that writes or deletes the tunnel
# file, proposed with the root's Terraform plan beside Ansible's check, and applied Terraform first, then Ansible with the
# tunnel's credential in the play's environment. Against stand-ins for git, terraform, ansible-inventory and
# ansible-playbook, and Cloudflare's and GitHub's APIs stubbed: nothing is reached. A tenant root of the spec's own.
RSpec.describe "Cloudflare Tunnel jobs" do
  include_context "terraform stand-ins"

  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:account) { "fedcba9876543210fedcba9876543210" }
  let(:zone_id) { "0123456789abcdef0123456789abcdef" }
  let(:root) { "tf-config/tenants/apps" }
  let(:ssh_key) { "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----" }
  let(:secret) { "c2VjcmV0LXNlY3JldC1zZWNyZXQtc2VjcmV0LXNlY3I=" }
  let(:credential) { { AccountTag: account, TunnelID: "6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10", TunnelSecret: secret }.to_json }
  let(:route) { { "hostname" => "shadetree.hostilecity.net", "vm" => "prod-shadetree", "port" => 443, "scheme" => "https" } }
  let(:tunnel) { { "name" => "cloudflared", "tunnel_name" => "apps", "account_id" => account, "dns_zone" => "hostilecity.net" } }
  let(:random_lock) { %(provider "registry.terraform.io/hashicorp/random" {\n  version = "3.7.2"\n}\n) }

  def services(routes = []) = { ServiceCatalog::TUNNEL => { "tunnel_name" => "apps" }.merge(routes.any? ? { "routes" => routes } : {}) }

  def services_file(routes = []) = Generated::ServicesFile.new(tenant: "apps", name: "cloudflared", services: services(routes), catalog:)

  def tunnel_file(routes = []) = Generated::TunnelFile.new(tenant: "apps", **tunnel.symbolize_keys, routes:)

  def recap(changed: 0, unreachable: 0, failed: 0) = answer("recap", "cloudflared-vm.hostilecity.net : ok=9 changed=#{changed} unreachable=#{unreachable} failed=#{failed} skipped=0")

  # A plan of the tunnel's module: its tunnel, its secret and each record to create, and anything else asked for.
  def tunnel_plan(records: [], other: [], install: true)
    changes = [ *([ "module.tunnel_cloudflared.random_bytes.secret", "module.tunnel_cloudflared.cloudflare_zero_trust_tunnel_cloudflared.this" ] if install),
                *records.map { %(module.tunnel_cloudflared.cloudflare_record.route["#{_1}"]) }, *other ]
    { "format_version" => "1.2", "configuration" => { "root_module" => { "module_calls" => { "tunnel_cloudflared" => { "source" => "../../modules/cloudflare_tunnel" } } } },
      "resource_changes" => changes.map { { "address" => _1, "module_address" => _1[/\Amodule\.[^.]+/], "mode" => "managed", "type" => _1.split(".")[-2].sub(/\[.*/, ""),
                                            "change" => { "actions" => [ "create" ], "after" => {} } } } }
  end

  # The secrets the stand-ins printed, masked by name in the run's log, and none of their values.
  def expect_masked(run)
    text = lines(run).join("\n")
    expect(lines(run)).to include("credential: [tunnel_credential+tunnel_secret]", "secret alone: [tunnel_secret]", "bucket key: [state_bucket_key]")
    expect(text).not_to include(secret)
    expect(text).not_to include(JSON.parse(Integration.for("state_bucket").credential).fetch("private_key").lines[1].strip)
  end

  def main_has(path, content)
    FileUtils.mkdir_p(fake.join("files", File.dirname(path)))
    fake.join("files", path).write(content)
  end

  def fingerprint(content, plan) = Runs::TunnelWork::TunnelPlan.for(Runs::ServicesPlan.for(content, File.read(fake.join("head")).strip, nil), Runs::TerraformPlan.new(plan)).fingerprint

  def records!(hostname, found: []) = stub_request(:get, "https://api.cloudflare.com/client/v4/zones/#{zone_id}/dns_records?name=#{hostname}").to_return(status: 200, body: { result: found }.to_json, headers: { "Content-Type" => "application/json" })

  before do
    new_tenant!("apps", root_written: true)
    StoredCatalog.record!(catalog:, commit_sha: main_sha)
    cloudflare_checked!("hostilecity.net", ids: { "hostilecity.net" => zone_id }, account:)
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: ssh_key, actor: operator) }
    Instance.create!(tenant: "apps", name: "cloudflared", address: "module.cloudflared", in_git: true, in_state: true, dns_name: "cloudflared-vm.hostilecity.net")
    FileUtils.mkdir_p(fake.join("files/ansible"))
    main_has("#{root}/.terraform.lock.hcl", Generated::Header.wrap(%(provider "registry.terraform.io/cloudflare/cloudflare" {\n  version = "4.52.8"\n}\n)))
    answer("inventory.json", { "_meta" => { "hostvars" => { "cloudflared-vm.hostilecity.net" => { "instance_tenant" => "apps", "instance_name" => "cloudflared" } } } }.to_json)
    answer("credential", credential)
    answer("lock_after", %(# This file is maintained automatically by "terraform init".\n\n#{random_lock}))
    plan_json(tunnel_plan)
    recap
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- "$(basename "$0")" "$@")
    { "ansible-inventory" => %(cat "#{fake}/inventory.json"),
      # Each prints the secrets it was given, as a tool's own error could, so a spec sees that the log masks them.
      "ansible-playbook" => <<~SH,
        if [ -n "$OP_WORKS_TUNNEL_CREDENTIAL" ]; then
          echo "credential: $OP_WORKS_TUNNEL_CREDENTIAL"
          ruby --disable-gems -rjson -e 'puts "secret alone: " + JSON.parse(ENV.fetch("OP_WORKS_TUNNEL_CREDENTIAL")).fetch("TunnelSecret")'
        fi
        echo "PLAY RECAP ****"; cat "#{fake}/recap"; echo
      SH
      "terraform" => <<~SH }.each do |tool, body|
        if [ -n "$GOOGLE_CREDENTIALS" ]; then ruby --disable-gems -rjson -e 'warn "bucket key: " + JSON.parse(ENV.fetch("GOOGLE_CREDENTIALS")).fetch("private_key").lines[1]'; fi
        case "$1" in
          init) echo "Terraform has been successfully initialized!"; case "$*" in *-backend=false*) [ -f "#{fake}/init_fails" ] && exit 1; cp "#{fake}/lock_after" .terraform.lock.hcl ;; *) touch .initialised ;; esac ;;
          plan) echo "Plan: 2 to add, 0 to change, 0 to destroy."; exit "$(cat "#{fake}/plan_exit")" ;;
          show) cat "#{fake}/plan.json" ;;
          apply) [ -f "#{fake}/apply_fails" ] && exit 1; echo "Apply complete!" ;;
          output) [ -f .initialised ] || { echo "Backend initialization required" >&2; exit 1; }; cat "#{fake}/credential" ;;
        esac
      SH
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    [ Runs::ServiceProposeJob, Runs::ServiceApplyJob, Runs::ServiceInstallJob ].each do |job|
      stub_const("#{job}::WORKSPACES", -> { workspaces })
      stub_const("#{job}::PLUGIN_CACHE", -> { workspaces.join("plugins") })
      stub_const("#{job}::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
    end
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls")
      .to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
  end

  # Each way main's services file is there and can't be read: { why => what makes it so }.
  def unreadable_files
    path = "#{root}/instance_cloudflared.services.yml"
    { "edited by hand" => -> { main_has(path, "cloudflare_tunnel: {}\n") },
      "a field the catalog doesn't know" => -> { main_has(path, Generated::Header.wrap("cloudflare_tunnel:\n  tunnel_name: apps\n  other: x\n")) },
      "without a required input" => -> { main_has(path, Generated::Header.wrap("cloudflare_tunnel: {}\n")) },
      "not YAML" => -> { main_has(path, Generated::Header.wrap("cloudflare_tunnel: [\n")) },
      "no catalog recorded" => -> { main_has(path, services_file([ route ]).content) && allow(StoredCatalog).to(receive(:catalog).and_return(nil)) } }
  end

  def propose(files, title: "Install Cloudflare Tunnel on cloudflared in apps", uninstall: nil)
    file = { "name" => "cloudflared", "services" => files.first, "uninstall" => uninstall }.compact
    ChangeRequest.propose!(root: "apps", title:, kind: "services", actor: operator, files: [ { "services" => file }, *files.drop(1) ])
  end

  def proposed(change)
    run = Run.where(job_type: "service_propose").last
    Runs::ServiceProposeJob.perform_now(run.id)
    [ run.reload, change.reload ]
  end

  describe Runs::ServiceProposeJob do
    it "writes both files and the lock file with hashicorp/random, plans the root and checks Ansible, and binds one approval to both" do
      change = propose([ services, { "tunnel" => tunnel.merge("routes" => [], "install" => true) } ])
      run, change = proposed(change)
      expect(run).to have_attributes(state: "succeeded", summary: "Terraform: 2 to add, 0 to change, 0 to destroy. Ansible's check: nothing would change.")
      expect(change).to have_attributes(state: "waiting_for_approval", plan_hash: fingerprint(services_file.content, tunnel_plan))
      expect(tool_calls("git", "add").sole["args"]).to eq([ "add", "--", "#{root}/instance_cloudflared.services.yml", "#{root}/instance_cloudflared.tunnel.tf", "#{root}/.terraform.lock.hcl" ])
      init = tool_calls("terraform", "init").first
      expect(init["args"]).to eq(%w[init -input=false -no-color -backend=false])
      expect(init["env"]).not_to include("GOOGLE_CREDENTIALS", "TF_VAR_cloudflare_api_token")
      plan = tool_calls("terraform", "plan").sole
      expect(plan["dir"]).to end_with(root)
      expect(plan["env"]["TF_VAR_cloudflare_api_token"]).to eq("cf-token-#{'c' * 30}")
      expect(tool_calls("ansible-playbook").sole["args"]).to include("--check", "playbook.yml")
      expect(lines(run)).to include("Recorded hashicorp/random in #{root}/.terraform.lock.hcl, as terraform init locks it (ADR 0012).", "Created #{root}/instance_cloudflared.tunnel.tf")
      expect(lines(run).join("\n")).not_to include("cf-token-#{'c' * 30}")
      expect(a_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").with { JSON.parse(_1.body)["body"].include?("applies main with Terraform, then Ansible") }).to have_been_made
    end

    it "keeps a hand-written lock file as Terraform writes it, and leaves one that has hashicorp/random as it is" do
      main_has("#{root}/.terraform.lock.hcl", %(provider "registry.terraform.io/cloudflare/cloudflare" {}\n))
      change = propose([ services, { "tunnel" => tunnel.merge("routes" => [], "install" => true) } ])
      _run, change = proposed(change)
      expect(change.state).to eq("waiting_for_approval")
      expect(fake.join("calls").read).to include("-backend=false")

      main_has("#{root}/.terraform.lock.hcl", random_lock)
      main_has("#{root}/instance_cloudflared.services.yml", services_file.content)
      main_has("#{root}/instance_cloudflared.tunnel.tf", tunnel_file.content)
      InstanceService.create!(tenant: "apps", name: "cloudflared", state: "generated", services: services, commit_sha: main_sha, synced_at: Time.current)
      FileUtils.rm(fake.join("calls"))
      records!("shadetree.hostilecity.net")
      plan_json(tunnel_plan(records: [ "shadetree.hostilecity.net" ], install: false))
      change.update_columns(state: "rejected")
      route_change = propose([ services([ route ]), { "tunnel" => tunnel.merge("routes" => [ "shadetree.hostilecity.net" ]) } ], title: "Route")
      run, route_change = proposed(route_change)
      expect(route_change.state).to eq("waiting_for_approval")
      expect(tool_calls("terraform", "init").map { _1["args"] }).not_to include(%w[init -input=false -no-color -backend=false])
      expect(tool_calls("git", "add").sole["args"].last).to eq("#{root}/instance_cloudflared.tunnel.tf")
      expect(lines(run)).to include("No DNS record in Cloudflare for shadetree.hostilecity.net.")
    end

    it "refuses a new hostname that already has a record in Cloudflare, before anything is pushed" do
      records!("shadetree.hostilecity.net", found: [ { id: "r1", type: "A", name: "shadetree.hostilecity.net" } ])
      change = propose([ services([ route ]), { "tunnel" => tunnel.merge("routes" => [ "shadetree.hostilecity.net" ]) } ], title: "Route")
      run, change = proposed(change)
      expect(change).to have_attributes(state: "failed", failure: "shadetree.hostilecity.net already has a DNS record that doesn't point at this tunnel. Remove it in Cloudflare first.")
      expect(run.failure_reason).to eq("refused")
      expect(tool_calls("git", "push")).to be_empty
    end

    it "asks Cloudflare nothing when main's services file can't be read: its own live routes would look like another's" do
      unreadable_files.each do |why, prepare|
        change = propose([ services([ route ]), { "tunnel" => tunnel.merge("routes" => [ "shadetree.hostilecity.net" ]) } ], title: "Route")
        prepare.()
        _run, change = proposed(change)
        expect(change).to have_attributes(state: "failed", failure: "main's services file can't be read, so its routes can't be told: nothing was pushed"), why
      end
      expect(a_request(:get, %r{/dns_records})).not_to have_been_made
      expect(tool_calls("git", "push")).to be_empty
    end

    it "fails when Cloudflare doesn't answer the lookup, can't be reached, or the zone isn't the token's" do
      stub_request(:get, %r{/dns_records}).to_return(status: 500, body: "{}")
      change = propose([ services([ route ]), { "tunnel" => tunnel.merge("routes" => [ "shadetree.hostilecity.net" ]) } ], title: "Route")
      _run, change = proposed(change)
      expect(change.failure).to eq("Cloudflare didn't answer the record lookup for shadetree.hostilecity.net (HTTP 500): nothing was pushed. Wait a moment, then try again")

      stub_request(:get, %r{/dns_records}).to_raise(Errno::ECONNREFUSED)
      change = propose([ services([ route ]), { "tunnel" => tunnel.merge("routes" => [ "shadetree.hostilecity.net" ]) } ], title: "Route")
      _run, change = proposed(change)
      expect(change.failure).to eq("couldn't reach api.cloudflare.com (ECONNREFUSED): nothing was pushed. Wait a moment, then try again")

      cloudflare_checked!("example.org", account:)
      change = propose([ services([ route ]), { "tunnel" => tunnel.merge("routes" => [ "shadetree.hostilecity.net" ]) } ], title: "Route")
      _run, change = proposed(change)
      expect(change.failure).to eq("hostilecity.net isn't a zone the Cloudflare token can edit: nothing was pushed")
    end

    it "refuses a plan that changes anything outside the tunnel's module" do
      vm_access! # else refused first, for making an instance without the console's key
      plan_json(tunnel_plan(other: [ "module.cloudflared.vsphere_virtual_machine.this" ]))
      change = propose([ services, { "tunnel" => tunnel.merge("routes" => [], "install" => true) } ])
      _run, change = proposed(change)
      expect(change.failure).to eq("the plan also changes module.cloudflared.vsphere_virtual_machine.this, outside cloudflared's tunnel: apply apps's pending changes first, then make this change again; nothing was changed")
    end

    it "refuses a route change whose plan would create, replace or delete the tunnel or its secret, and puts a drifted record back" do
      main_has("#{root}/.terraform.lock.hcl", random_lock)
      records!("shadetree.hostilecity.net")
      files = [ services([ route ]), { "tunnel" => tunnel.merge("routes" => [ "shadetree.hostilecity.net" ]) } ]
      address = "module.tunnel_cloudflared.cloudflare_zero_trust_tunnel_cloudflared.this"
      { %w[create] => "create", %w[delete create] => "delete and create", %w[delete] => "delete" }.each do |actions, words|
        plan = tunnel_plan(records: [ "shadetree.hostilecity.net" ], install: false)
        plan["resource_changes"] << { "address" => address, "module_address" => "module.tunnel_cloudflared", "mode" => "managed", "type" => "cloudflare_zero_trust_tunnel_cloudflared",
                                      "change" => { "actions" => actions, "after" => {} } }
        plan_json(plan)
        _run, change = proposed(propose(files, title: "Route"))
        expect(change.failure).to eq("the plan would #{words} #{address}, which this change never does: nothing was changed"), words
        change.update_columns(state: "rejected")
      end
      # A drifted record is put back: an update of a record is a route change's.
      plan = tunnel_plan(install: false)
      plan["resource_changes"] << { "address" => 'module.tunnel_cloudflared.cloudflare_record.route["shadetree.hostilecity.net"]', "module_address" => "module.tunnel_cloudflared",
                                    "mode" => "managed", "type" => "cloudflare_record", "change" => { "actions" => [ "update" ], "after" => {} } }
      plan_json(plan)
      _run, change = proposed(propose(files, title: "Route"))
      expect(change.state).to eq("waiting_for_approval")
    end

    it "refuses an install whose plan would replace the tunnel's secret" do
      plan = tunnel_plan
      plan["resource_changes"].find { _1["address"].end_with?("random_bytes.secret") }["change"]["actions"] = %w[delete create]
      plan_json(plan)
      _run, change = proposed(propose([ services, { "tunnel" => tunnel.merge("routes" => [], "install" => true) } ]))
      expect(change.failure).to eq("the plan would delete and create module.tunnel_cloudflared.random_bytes.secret, which this change never does: nothing was changed")
    end

    it "fails when terraform init doesn't record hashicorp/random, or the root's integrations aren't set up" do
      answer("lock_after", "")
      change = propose([ services, { "tunnel" => tunnel.merge("routes" => [], "install" => true) } ])
      _run, change = proposed(change)
      expect(change.failure).to eq("terraform init didn't record hashicorp/random in #{root}/.terraform.lock.hcl")
      answer("init_fails", "")
      _run, change = proposed(propose([ services, { "tunnel" => tunnel.merge("routes" => [], "install" => true) } ]))
      expect(change.failure).to eq("terraform init couldn't add hashicorp/random to #{root}/.terraform.lock.hcl: if it couldn't connect, the worker needs outbound rules to " \
                                   "registry.terraform.io and releases.hashicorp.com (443)")
      fake.join("init_fails").delete

      Integration.for("state_bucket").destroy!
      change = propose([ services, { "tunnel" => tunnel.merge("routes" => [], "install" => true) } ])
      _run, change = proposed(change)
      expect(change.failure).to eq("State bucket is not set up in Settings, Integrations: Cloudflare Tunnel's changes run Terraform")
      state_bucket!(actor: operator)
      allow_any_instance_of(Integration).to receive(:credential).and_wrap_original do |original, *args|
        raise CredentialBox::Unreadable if original.receiver.provider == "state_bucket"

        original.call(*args)
      end
      change = propose([ services, { "tunnel" => tunnel.merge("routes" => [], "install" => true) } ])
      _run, change = proposed(change)
      expect(change.failure).to eq("a saved credential can't be opened by this worker: test the integrations in Settings")
    end

    it "checks the removal play beside the root's plan when the change removes the tunnel" do
      main_has("#{root}/instance_cloudflared.tunnel.tf", tunnel_file.content)
      InstanceService.create!(tenant: "apps", name: "cloudflared", state: "generated", services: services, commit_sha: main_sha, synced_at: Time.current)
      plan_json(tunnel_plan.merge("resource_changes" => tunnel_plan["resource_changes"].map { _1.deep_merge("change" => { "actions" => [ "delete" ] }) }))
      change = propose([ {}, { "delete" => "#{root}/instance_cloudflared.tunnel.tf" } ], title: "Remove", uninstall: [ ServiceCatalog::TUNNEL ])
      run, change = proposed(change)
      expect(change.state).to eq("waiting_for_approval")
      expect(tool_calls("ansible-playbook").map { _1["args"].first }).to eq(%w[cloudflare_tunnel_remove.yml playbook.yml])
      expect(run.summary).to end_with("Cloudflare Tunnel's removal checked: on apply, Ansible stops cloudflared, then Terraform destroys the tunnel.")
      expect(lines(run)).to include("Deleted #{root}/instance_cloudflared.tunnel.tf")

      recap(failed: 1)
      change.update_columns(state: "failed", merge_sha: "c" * 40)
      plan_json(tunnel_plan)
      change.plan_again!(actor: operator)
      _run, change = proposed(change)
      expect(change.failure).to start_with("the plan would create module.tunnel_cloudflared.random_bytes.secret and create module.tunnel_cloudflared.cloudflare_zero_trust_tunnel_cloudflared.this, which removing the tunnel never does")
      change.update_columns(state: "failed")
      plan_json(tunnel_plan.merge("resource_changes" => tunnel_plan["resource_changes"].map { _1.deep_merge("change" => { "actions" => [ "delete" ] }) }))
      change.plan_again!(actor: operator)
      run, = proposed(change)
      expect(run.summary).to include("Cloudflare Tunnel's removal: its check didn't finish; read the log before approving.")
    end

    it "refuses a tunnel file to delete that main hasn't got" do
      change = propose([ {}, { "delete" => "#{root}/instance_cloudflared.tunnel.tf" } ], title: "Remove", uninstall: [ ServiceCatalog::TUNNEL ])
      _run, change = proposed(change)
      expect(change.failure).to eq("#{root}/instance_cloudflared.tunnel.tf isn't on main: nothing to delete")
    end
  end

  describe "a retire (owner, 2026-12-17)" do
    before { stub_const("Runs::ProposeJob::WORKSPACES", -> { workspaces }) }

    def retire_plan(tunnel_actions)
      plan = fleet_plan_with("cloudflared", "delete")
      plan["resource_changes"] += [ "random_bytes.secret", "cloudflare_zero_trust_tunnel_cloudflared.this", 'cloudflare_record.route["shadetree.hostilecity.net"]' ].map do |resource|
        { "address" => "module.tunnel_cloudflared.#{resource}", "module_address" => "module.tunnel_cloudflared", "mode" => "managed", "type" => resource.split(".").first,
          "change" => { "actions" => tunnel_actions, "after" => nil } }
      end
      plan
    end

    def retire!(files)
      change = ChangeRequest.propose!(root: "apps", title: "Retire cloudflared in apps", kind: "retire", actor: operator, files:)
      Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
      change.reload
    end

    it "deletes the tunnel file with the instance's, and its plan may delete the tunnel's module, never more and never without it" do
      main_has("#{root}/instance_cloudflared.tf", Generated::Header.wrap(%(module "cloudflared" {\n}\n)))
      main_has("#{root}/instance_cloudflared.tunnel.tf", tunnel_file.content)
      plan_json(retire_plan(%w[delete]))
      files = [ { "delete" => "#{root}/instance_cloudflared.tf" }, { "delete" => "#{root}/instance_cloudflared.tunnel.tf" } ]
      change = retire!(files)
      expect(change.failure).to be_nil
      expect(change.state).to eq("waiting_for_approval")
      expect(tool_calls("git", "add").last["args"]).to eq([ "add", "--", "#{root}/instance_cloudflared.tf", "#{root}/instance_cloudflared.tunnel.tf" ])
      change.update_columns(state: "rejected")

      plan_json(retire_plan(%w[delete create]))
      expect(retire!(files).failure).to start_with("the plan would delete and create module.tunnel_cloudflared.random_bytes.secret")
      ChangeRequest.update_all(state: "rejected")
      plan_json(retire_plan(%w[delete]))
      expect(retire!(files.first(1)).failure).to start_with("the plan would delete module.tunnel_cloudflared.random_bytes.secret, delete module.tunnel_cloudflared.cloudflare_zero_trust_tunnel_cloudflared.this")
    end
  end

  describe Runs::ServiceApplyJob do
    let!(:checks) { stub_ci(ci_passed) }

    before do
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
        .to_return(status: 200, body: { merged: true, sha: "c" * 40 }.to_json, headers: { "Content-Type" => "application/json" })
      answer("head", "c" * 40)
    end

    def approved(files, content:, plan:, uninstall: nil)
      file = { "name" => "cloudflared", "services" => files.first, "uninstall" => uninstall }.compact
      change = ChangeRequest.create!(root: "apps", title: "Tunnel", kind: "services", state: "waiting_for_approval", plan_hash: fingerprint(content, plan),
                                     head_sha: "b" * 40, base_sha: main_sha, pr_number: 42, branch: "console/change-1",
                                     files: [ { "services" => file }, *files.drop(1) ], **ChangeRequest.requested_by(operator))
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      change.reload
    end

    def applied(change)
      run = change.apply_run
      Runs::ServiceApplyJob.perform_now(run.id)
      [ run.reload, change.reload ]
    end

    it "applies Terraform first, then Ansible with the tunnel's credential in its environment alone, masked in the log" do
      main_has("#{root}/instance_cloudflared.services.yml", services_file.content)
      change = approved([ services, { "tunnel" => tunnel.merge("routes" => [], "install" => true) } ], content: services_file.content, plan: tunnel_plan)
      recap(changed: 7)
      run, change = applied(change)
      expect(run).to have_attributes(state: "succeeded", summary: "Applied: 7 tasks changed.")
      expect(change.state).to eq("applied")
      order = calls.filter_map { |call| [ call["tool"], call["args"].first ] if %w[terraform ansible-playbook].include?(call["tool"]) && %w[apply output playbook.yml].include?(call["args"].first) }
      expect(order).to eq([ %w[terraform apply], %w[terraform output], %w[ansible-playbook playbook.yml] ])
      output = tool_calls("terraform", "output").sole
      expect(output["args"]).to eq(%w[output -raw tunnel_cloudflared_credential])
      expect(output["env"]).not_to include("TF_VAR_cloudflare_api_token", "TF_VAR_vsphere_password")
      playbook = tool_calls("ansible-playbook").sole
      expect(playbook["env"]["OP_WORKS_TUNNEL_CREDENTIAL"]).to eq(credential)
      expect(playbook["args"]).not_to include(credential)
      expect_masked(run)
      expect(lines(run)).to include("Applied cloudflared's tunnel in #{root}.")
      expect(tool_calls("terraform", "plan").sole["args"]).to include("-lock-timeout=5m")
    end

    it "merges nothing when a new route has a record in Cloudflare by now, or Cloudflare can't be asked, and waits again" do
      merge = a_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
      old = route.merge("hostname" => "old.hostilecity.net")
      main_has("#{root}/instance_cloudflared.services.yml", services_file([ old ]).content)
      content = services_file([ old, route ]).content
      change = approved([ services([ old, route ]), { "tunnel" => tunnel.merge("routes" => %w[old.hostilecity.net shadetree.hostilecity.net]) } ], content:, plan: tunnel_plan)
      again = -> { change.approve!(actor: operator, plan_hash: change.plan_hash) && change.reload }
      records!("shadetree.hostilecity.net", found: [ { id: "r1" } ])
      run, change = applied(change)
      expect(run.failure_reason).to eq("refused")
      expect(change).to have_attributes(state: "waiting_for_approval", approved_at: nil, failure: "shadetree.hostilecity.net already has a DNS record that doesn't point at this tunnel. " \
                                                                                              "Remove it in Cloudflare first, then approve it again. Nothing was merged.")
      stub_request(:get, %r{/dns_records}).to_raise(Errno::ECONNREFUSED)
      _run, change = applied(again.())
      expect(change).to have_attributes(state: "waiting_for_approval", failure: "couldn't reach api.cloudflare.com (ECONNREFUSED): nothing was merged. Wait a moment, then approve it again")
      expect(merge).not_to have_been_made
      expect(tool_calls("terraform") + tool_calls("ansible-playbook")).to be_empty

      WebMock.reset_executed_requests!
      lookup = records!("shadetree.hostilecity.net") # and not the one main has, whose record is the tunnel's own
      applied(again.())
      expect(lookup).to have_been_made.once
      expect(merge).to have_been_made
    end

    describe "a new route, before the merge" do
      let(:merge) { a_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge") }
      let(:change) do
        main_has("#{root}/instance_cloudflared.services.yml", services_file.content)
        approved([ services([ route ]), { "tunnel" => tunnel.merge("routes" => [ "shadetree.hostilecity.net" ]) } ], content: services_file([ route ]).content, plan: tunnel_plan)
      end

      it "asks Cloudflare nothing when main's services file can't be read, and the change waits again" do
        change
        unreadable_files.each do |why, prepare|
          prepare.()
          change.approve!(actor: operator, plan_hash: change.plan_hash) unless change.reload.applying?
          applied(change.reload)
          expect(change).to have_attributes(state: "waiting_for_approval", failure: "main's services file can't be read, so its routes can't be told: nothing was merged"), why
        end
        expect(a_request(:get, %r{/dns_records})).not_to have_been_made
        expect(merge).not_to have_been_made
      end

      it "isn't asked about once merged: its record may be the tunnel's own by then" do
        change.update!(merge_sha: "c" * 40, merged_at: Time.current)
        applied(change)
        expect(a_request(:get, %r{/dns_records})).not_to have_been_made
        expect(tool_calls("git", "clone").size).to eq(1)
      end

      it "says that nothing was merged when main can't be cloned, and passes on that the worker is stopping" do
        fails = lambda do |reason, message|
          allow_any_instance_of(described_class).to receive(:clone).and_raise(Runs::Failure.new(reason, message))
          applied(change)
        end
        fails.("exit_status", "git clone exited with status 128")
        expect(change).to have_attributes(state: "waiting_for_approval", failure: "main couldn't be read (git clone exited with status 128): nothing was merged. Wait a moment, then approve it again")
        change.approve!(actor: operator, plan_hash: change.plan_hash)
        change.reload
        run, = fails.("interrupted", "the worker is stopping")
        expect(run.failure_reason).to eq("interrupted")
        expect(change).to have_attributes(state: "failed", failure: "the worker is stopping", plan_again?: true)
        expect(merge).not_to have_been_made
      end
    end

    # INSTANCE-MAINTENANCE: the role uses them only for an instance's first route here, or with no record of its own.
    it "gives the role who is in maintenance, in the check and in the apply, and reads the tunnel again after it" do
      Instance.create!(tenant: "legacy/shadetree", name: "prod-shadetree", address: "module.x", in_git: true, in_state: true).then { Maintenance.create!(instance: _1, on: true) }
      answer("inventory.json", { "_meta" => { "hostvars" => { "cloudflared-vm.hostilecity.net" => { "instance_tenant" => "apps", "instance_name" => "cloudflared", "cloudflare_tunnel_tunnel_name" => "apps" } } } }.to_json)
      main_has("#{root}/instance_cloudflared.services.yml", services_file.content)
      given = ->(play) { play["args"].each_cons(2).filter_map { |flag, value| JSON.parse(value) if flag == "--extra-vars" && !value.start_with?("@") } }
      applied(approved([ services, { "tunnel" => tunnel.merge("routes" => [], "install" => true) } ], content: services_file.content, plan: tunnel_plan))
      expect(given.(tool_calls("ansible-playbook").sole)).to eq([ { "cloudflare_tunnel_maintenance" => [ "prod-shadetree" ], "cloudflare_tunnel_renamed" => [] } ])
      expect(Run.where(job_type: "tunnel_read").sole).to have_attributes(state: "queued", parameters: { "tenant" => "apps", "instance" => "cloudflared" })
      run = Run.where(job_type: "service_check").sole # it follows the apply
      stub_const("Runs::ServiceCheckJob::WORKSPACES", -> { workspaces })
      stub_const("Runs::ServiceCheckJob::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
      Runs::ServiceCheckJob.perform_now(run.id)
      check = tool_calls("ansible-playbook").last
      expect(check["args"]).to include("--check")
      expect(given.(check).first).to include("cloudflare_tunnel_maintenance" => [ "prod-shadetree" ])
    end

    it "records the tunnel's steps (CHANGE-STEPS)", :records_steps do
      main_has("#{root}/instance_cloudflared.services.yml", services_file.content)
      recap(changed: 7)
      _run, change = applied(approved([ services, { "tunnel" => tunnel.merge("routes" => [], "install" => true) } ], content: services_file.content, plan: tunnel_plan))
      expect(steps_of(change)).to eq([ "final_checks done", "update_tunnel done", "update_services done" ])

      content = Generated::ServicesFile.new(tenant: "apps", name: "cloudflared", services: {}, catalog:).content
      main_has("#{root}/instance_cloudflared.services.yml", content)
      plan = tunnel_plan.merge("resource_changes" => tunnel_plan["resource_changes"].map { _1.deep_merge("change" => { "actions" => [ "delete" ] }) })
      plan_json(plan)
      _run, change = applied(approved([ {}, { "delete" => "#{root}/instance_cloudflared.tunnel.tf" } ], content:, plan:, uninstall: [ ServiceCatalog::TUNNEL ]))
      expect(steps_of(change)).to eq([ "final_checks done", "stop_tunnel done", "delete_tunnel done", "update_services done" ])
    end

    it "stops cloudflared before Terraform destroys the tunnel, reading no credential, and stops there when the play doesn't finish" do
      main_has("#{root}/instance_cloudflared.services.yml", Generated::ServicesFile.new(tenant: "apps", name: "cloudflared", services: {}, catalog:).content)
      content = fake.join("files", root, "instance_cloudflared.services.yml").read
      plan = tunnel_plan.merge("resource_changes" => tunnel_plan["resource_changes"].map { _1.deep_merge("change" => { "actions" => [ "delete" ] }) })
      plan_json(plan)
      change = approved([ {}, { "delete" => "#{root}/instance_cloudflared.tunnel.tf" } ], content:, plan:, uninstall: [ ServiceCatalog::TUNNEL ])
      app = Instance.create!(tenant: "legacy/shadetree", name: "prod-shadetree", address: "module.x", in_git: true, in_state: true)
      paged = Maintenance.create!(instance: app, on: true, tunnels: [ Instance.find_by!(name: "cloudflared").id ])
      _run, change = applied(change)
      expect(change.state).to eq("applied")
      expect(paged.reload).to have_attributes(on: false, tunnels: []) # its page went with the tunnel (INSTANCE-MAINTENANCE)
      expect(AuditEvent.where(action: "maintenance.ended").sole.target_id).to eq(app.id)
      paged.update!(on: true, tunnels: [ Instance.find_by!(name: "cloudflared").id ])
      order = calls.filter_map { |call| [ call["tool"], call["args"].first ] if (call["tool"] == "terraform" && call["args"].first == "apply") || call["tool"] == "ansible-playbook" }
      expect(order).to eq([ %w[ansible-playbook cloudflare_tunnel_remove.yml], %w[terraform apply], %w[ansible-playbook playbook.yml] ])
      expect(tool_calls("terraform", "output")).to be_empty

      FileUtils.rm(fake.join("calls"))
      recap(failed: 1)
      change = approved([ {}, { "delete" => "#{root}/instance_cloudflared.tunnel.tf" } ], content:, plan:, uninstall: [ ServiceCatalog::TUNNEL ])
      _run, change = applied(change)
      expect(change.failure).to eq("Ansible didn't stop cloudflared on cloudflared (0 unreachable, 1 failed): nothing else was applied, and the tunnel is still there")
      expect(change).not_to be_untouched # its removal ran, though Terraform's apply didn't
      expect(tool_calls("terraform", "apply")).to be_empty
      expect(paged.reload.on).to be(true)

      change.update_columns(state: "rejected")
      answer("recap", "cloudflared-vm.hostilecity.net : ok=0 changed=0 unreachable=1 failed=0 skipped=0")
      change = approved([ {}, { "delete" => "#{root}/instance_cloudflared.tunnel.tf" } ], content:, plan:, uninstall: [ ServiceCatalog::TUNNEL ])
      _run, change = applied(change)
      expect(change).to have_attributes(state: "failed", failure: start_with("Can't reach cloudflared"), untouched?: true)
      expect(tool_calls("terraform", "apply")).to be_empty
      answer("recap", "")
      change.update!(state: "applying", approved_plan_hash: change.plan_hash, approved_head_sha: "c" * 40)
      again = Runs.start!(job_type: "service_apply", parameters: { tenant: "apps", change_request: change.id }, actor: operator)
      Runs::ServiceApplyJob.perform_now(again.id)
      expect(change.reload.failure).to end_with("(no recap): nothing else was applied, and the tunnel is still there")
    end

    it "applies nothing when the merged commit's plan isn't the approved one, and waits for approval again" do
      main_has("#{root}/instance_cloudflared.services.yml", services_file.content)
      change = approved([ services, { "tunnel" => tunnel.merge("routes" => [], "install" => true) } ], content: services_file.content, plan: tunnel_plan)
      plan_json(tunnel_plan(records: [ "x.hostilecity.net" ]))
      run, change = applied(change)
      expect(run).to have_attributes(state: "failed", failure_reason: "needs_approval",
                                     summary: "Main changed since the approved check. Terraform: 3 to add, 0 to change, 0 to destroy. Ansible's check: nothing would change.")
      expect(change).to have_attributes(state: "waiting_for_approval", plan_hash: fingerprint(services_file.content, tunnel_plan(records: [ "x.hostilecity.net" ])))
      expect(change).to be_untouched
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "fails without a credential the root's output gives" do
      main_has("#{root}/instance_cloudflared.services.yml", services_file.content)
      [ "", "not json at all", [ 1 ].to_json, { TunnelSecret: 7 }.to_json ].each do |output|
        answer("credential", output)
        change = approved([ services, { "tunnel" => tunnel.merge("routes" => [], "install" => true) } ], content: services_file.content, plan: tunnel_plan)
        _run, change = applied(change)
        expect(change.failure).to eq("the root's tunnel_cloudflared_credential output isn't a tunnel's credentials: nothing was changed on cloudflared"), output
        expect(tool_calls("ansible-playbook").map { _1["args"].first }).not_to include("playbook.yml")
        change.update_columns(state: "superseded") # merged and failed, it would hold the file
      end
    end

    # TUNNEL-REBUILD: a change that writes no tunnel file plans nothing, so its clone is one Terraform never ran in.
    describe "a change that leaves the tunnel's file alone" do
      def recorded!(services = services([ route ])) = InstanceService.create!(tenant: "apps", name: "cloudflared", state: "generated", services:, commit_sha: main_sha, synced_at: Time.current)

      def plain(first, content)
        fingerprint = Runs::ServicesPlan.for(content, "c" * 40, nil).fingerprint
        change = ChangeRequest.create!(root: "apps", title: "Services", kind: "services", state: "waiting_for_approval", plan_hash: fingerprint, head_sha: "b" * 40, base_sha: main_sha,
                                       pr_number: (42 unless first["main"]), branch: ("console/change-1" unless first["main"]), files: [ { "services" => first.merge("name" => "cloudflared") } ],
                                       **ChangeRequest.requested_by(operator))
        change.approve!(actor: operator, plan_hash: fingerprint)
        change.reload
      end

      def expect_credential_given(run)
        expect(calls.select { _1["tool"] == "terraform" }.map { _1["args"].first }).to eq(%w[init output])
        calls.select { _1["tool"] == "terraform" }.each do |call|
          expect(call["env"]).to include("GOOGLE_CREDENTIALS")
          expect(call["env"]).not_to include("TF_VAR_cloudflare_api_token", "TF_VAR_vsphere_password")
        end
        play = tool_calls("ansible-playbook", "playbook.yml").sole
        expect(play["env"]["OP_WORKS_TUNNEL_CREDENTIAL"]).to eq(credential)
        expect(play["env"]).not_to include("GOOGLE_CREDENTIALS")
        expect(play["args"].join(" ")).not_to include(secret)
        expect_masked(run)
      end

      it "gives an edited route's play the credential, reading it with the state bucket's key alone" do
        recorded!
        content = services_file([ route.merge("port" => 8443) ]).content
        main_has("#{root}/instance_cloudflared.services.yml", content)
        run, change = applied(plain({ "services" => services([ route.merge("port" => 8443) ]) }, content))
        expect([ change.state, change.failure ]).to eq([ "applied", nil ])
        expect_credential_given(run)
      end

      it "gives Check and approve's play the credential, so an instance that lost it gets it back" do
        recorded!
        content = services_file([ route ]).content
        main_has("#{root}/instance_cloudflared.services.yml", content)
        run, change = applied(plain({ "services" => services([ route ]), "main" => true }, content))
        expect([ change.state, change.failure ]).to eq([ "applied", nil ])
        expect_credential_given(run)
      end

      it "fails the change before any play when the credential can't be read, or main has a tunnel the console hasn't recorded" do
        content = services_file([ route ]).content
        main_has("#{root}/instance_cloudflared.services.yml", content)
        _run, change = applied(plain({ "services" => services([ route ]) }, content))
        expect(change).to have_attributes(state: "failed", failure: start_with("main has Cloudflare Tunnel on cloudflared, which the console hasn't read yet: nothing was changed on it."))
        expect(tool_calls("terraform")).to be_empty

        change.update_columns(state: "superseded") # merged and failed, it would hold the file
        recorded!
        fake.join("credential").delete # terraform output fails
        _run, change = applied(plain({ "services" => services([ route ]) }, content))
        expect(change).to have_attributes(state: "failed", failure: start_with("cloudflared's Cloudflare Tunnel credential couldn't be read from Terraform's state"))
        expect(change).to be_untouched
        expect(tool_calls("ansible-playbook")).to be_empty
      end

      it "opens no state bucket key for an instance without the tunnel, and reads nothing when main has it no more" do
        content = Generated::ServicesFile.new(tenant: "apps", name: "cloudflared", services: { "docker" => {} }, catalog:).content
        main_has("#{root}/instance_cloudflared.services.yml", content)
        allow(Integration).to receive(:for).and_call_original
        _run, change = applied(plain({ "services" => { "docker" => {} } }, content))
        expect(change.state).to eq("applied")
        expect(Integration).not_to have_received(:for).with("state_bucket")

        recorded!
        _run, change = applied(plain({ "services" => { "docker" => {} } }, content))
        expect(change.state).to eq("applied")
        expect(Integration).to have_received(:for).with("state_bucket")
        expect(tool_calls("terraform")).to be_empty
        expect(tool_calls("ansible-playbook").map { _1["env"].key?("OP_WORKS_TUNNEL_CREDENTIAL") }).to eq([ false, false ])
      end
    end
  end

  # TUNNEL-REBUILD: the install after a rebuild, whose new system disk has no credential.
  describe Runs::ServiceInstallJob do
    let(:content) { services_file([ route ]).content }
    let(:rebuild) do
      write = { "name" => "cloudflared", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 1024, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "hostilecity.net",
                "image_ovf" => "/rails/storage/images/debian13-2026-w51/debian13-2026-w51.ova", "disk_label" => "disk0", "rebuild" => (ChangeRequest.maximum(:id).to_i + 1).to_s }
      ChangeRequest.create!(id: write["rebuild"].to_i, root: "apps", title: "Rebuild cloudflared", kind: "rebuild", state: "applied", files: [ { "write" => write } ],
                            services_plan_hash: Runs::ServicesPlan.for(content, main_sha, nil).fingerprint, **ChangeRequest.requested_by(operator))
    end

    before do
      main_has("#{root}/instance_cloudflared.services.yml", content)
      allow(VsphereGuestinfo).to receive(:new).and_return(instance_double(VsphereGuestinfo, ipv4: Tenant.by_key("apps").pool_range.first.to_s))
    end

    def recorded!(services = services([ route ])) = InstanceService.create!(tenant: "apps", name: "cloudflared", state: "generated", services:, commit_sha: main_sha, synced_at: Time.current)

    def installed = Runs.install_services!(change: rebuild, actor: Audit::SYSTEM).tap { described_class.perform_now(_1.id) }.reload

    it "gives the play the tunnel's credential in its environment alone, masked in the log, from a root never initialised" do
      recorded!
      run = installed
      expect([ run.state, run.failure_said ]).to eq([ "succeeded", nil ])
      terraform = tool_calls("terraform")
      expect(terraform.map { _1["args"] }).to eq([ %w[init -input=false -no-color], %w[output -raw tunnel_cloudflared_credential] ])
      expect(terraform.map { _1["dir"] }).to all(end_with(root))
      terraform.each do |call|
        expect(call["env"]).to include("GOOGLE_CREDENTIALS")
        expect(call["env"]).not_to include("TF_VAR_cloudflare_api_token", "TF_VAR_vsphere_password")
      end
      play = tool_calls("ansible-playbook", "playbook.yml").sole
      expect(play["env"]["OP_WORKS_TUNNEL_CREDENTIAL"]).to eq(credential)
      expect(play["env"]).not_to include("GOOGLE_CREDENTIALS")
      expect(play["args"].join(" ")).not_to include(secret)
      expect_masked(run)
    end

    it "fails before any play when the credential can't be read" do
      recorded!
      [ "", { TunnelSecret: 7 }.to_json ].each do |output|
        answer("credential", output)
        expect(installed).to have_attributes(state: "failed", failure_said: "the root's tunnel_cloudflared_credential output isn't a tunnel's credentials: nothing was changed on cloudflared")
      end
      fake.join("credential").delete # terraform output fails
      expect(installed).to have_attributes(state: "failed", failure_reason: "exit_status",
                                           failure_said: match(/\Acloudflared's Cloudflare Tunnel credential couldn't be read from Terraform's state \(.*status 1.*\): nothing was changed on cloudflared\z/))
      expect(tool_calls("ansible-playbook")).to be_empty
    end

    it "fails before any play when main has a tunnel the console hasn't recorded" do
      recorded!({ "docker" => {} })
      run = installed
      expect(run).to have_attributes(state: "failed", failure_reason: "refused", failure_said: "main has Cloudflare Tunnel on cloudflared, which the console hasn't read yet: nothing was changed on it. " \
                                                                                              "Press Refresh on its page, then try again")
      # A file edited by hand is never recorded with its services: Refresh alone would go round in circles.
      InstanceService.update_all(state: "edited", services: {})
      expect(installed.failure_said).to eq("cloudflared's services file on main was edited by hand, so the console can't use it: nothing was changed on cloudflared. " \
                                           "Put the file right first, then press Refresh on its page and try again")
      expect(tool_calls("terraform")).to be_empty
      expect(tool_calls("ansible-playbook")).to be_empty
    end

    it "fails when the state bucket isn't set up, or its key can't be opened" do
      recorded!
      allow(Integration).to receive(:for).and_call_original
      bucket = Integration.for("state_bucket")
      allow(Integration).to receive(:for).with("state_bucket").and_return(bucket)
      allow(bucket).to receive(:credential).and_raise(CredentialBox::NoKey)
      expect(installed.failure_said).to eq("a saved credential can't be opened by this worker: test the integrations in Settings")
      allow(bucket).to receive(:set_up?).and_return(false)
      expect(installed.failure_said).to eq("#{bucket.label} is not set up in Settings, Integrations: cloudflared's Cloudflare Tunnel needs it")
      expect(fake.join("calls")).not_to exist # before the clone
    end

    it "gives nothing to an instance whose services file on main isn't YAML the console can read" do
      expect(described_class.new.send(:tunnel_listed?, "a: [")).to be(false)
    end
  end
end
