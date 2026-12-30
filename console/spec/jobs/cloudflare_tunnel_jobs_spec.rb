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

  # What the instance finds at the apps of new routes: { hostname => a word }.
  def origins(found = {}) = answer("origins", %(    "msg": #{"OP_WORKS_ORIGINS #{{ problems: found.map { |hostname, problem| { hostname:, vm: "x", port: 1, problem: } } }.to_json}".to_json}\n))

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
    origins
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- "$(basename "$0")" "$@")
    { "ansible-inventory" => %(cat "#{fake}/inventory.json"),
      # Each prints the secrets it was given, as a tool's own error could, so a spec sees that the log masks them.
      "ansible-playbook" => <<~SH,
        if [ -n "$OP_WORKS_TUNNEL_CREDENTIAL" ]; then
          echo "credential: $OP_WORKS_TUNNEL_CREDENTIAL"
          ruby --disable-gems -rjson -e 'puts "secret alone: " + JSON.parse(ENV.fetch("OP_WORKS_TUNNEL_CREDENTIAL")).fetch("TunnelSecret")'
        fi
        [ "$1" = tunnel_origins.yml ] && cat "#{fake}/origins"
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
      expect(change.failure).to eq("the plan also changes module.cloudflared.vsphere_virtual_machine.this, outside cloudflared's tunnel: put apps back as it should be first, then try again; nothing was changed")
      expect(change).to have_attributes(put_back_root: "apps", plan_again?: true) # its page offers both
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

  # TUNNEL-ROUTE-TAKEOVER: the hostname's record points to another tunnel, and moves here in place.
  describe "a route whose hostname is on another tunnel" do
    let(:host) { "shadetree.hostilecity.net" }
    let(:address) { "cloudflare_record.route_shadetree_hostilecity_net" }
    let(:other) { "11111111-2222-3333-4444-555555555555.cfargotunnel.com" }
    let(:ours) { "6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10.cfargotunnel.com" }
    let(:id) { "ab" * 16 }
    let(:found) { { id:, type: "CNAME", name: host, content: other, proxied: true } }
    let(:values) { tunnel.merge("routes" => [ host ]) }
    let(:kept) { { "record" => "#{zone_id}/#{id}", "from" => other } }
    let(:merge) { a_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge") }

    before do
      catalog.entries # read before every clone's is this one
      allow(ServiceCatalog).to receive(:new).and_return(catalog)
      Instance.find_by!(name: "cloudflared").update!(ipv4: "192.0.2.10")
      TunnelRead.create!(tenant: "apps", name: "cloudflared", state: "online", read_at: Time.current, vm: { "tunnel_id" => ours[0, 36] })
      main_has("#{root}/.terraform.lock.hcl", random_lock)
      main_has("#{root}/instance_cloudflared.services.yml", services_file.content)
      main_has("#{root}/instance_cloudflared.tunnel.tf", tunnel_file.content)
      InstanceService.create!(tenant: "apps", name: "cloudflared", state: "generated", services: services, commit_sha: main_sha, synced_at: Time.current)
      answer("head", "c" * 40)
      records!(host, found: [ found ])
      plan_json(moving)
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge")
        .to_return(status: 200, body: { merged: true, sha: "c" * 40 }.to_json, headers: { "Content-Type" => "application/json" })
    end

    # Terraform reads an imported record's content as unset (the provider's import).
    def moving(actions: %w[update], importing: true)
      change = { "actions" => actions, "before" => { "name" => "shadetree", "type" => "CNAME", "ttl" => 1, "proxied" => true, "content" => nil }, "after" => { "name" => "shadetree", "type" => "CNAME", "ttl" => 1, "proxied" => true, "content" => ours } }
      change["importing"] = { "id" => "#{zone_id}/#{id}" } if importing
      change["after"] = nil if (actions & %w[delete forget]).any?
      plan = tunnel_plan(install: false)
      plan.merge("resource_changes" => [ { "address" => address, "mode" => "managed", "type" => "cloudflare_record", "change" => change } ])
    end

    def adding = proposed(propose([ services([ route ]), { "tunnel" => values } ], title: "Route"))

    def approve_and_apply(change)
      stub_ci(ci_passed, head: change.head_sha)
      change.update_columns(branch: "console/change-1")
      main_has("#{root}/instance_cloudflared.services.yml", services_file([ route ]).content)
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      run = change.reload.apply_run
      Runs::ServiceApplyJob.perform_now(run.id)
      [ run.reload, change.reload ]
    end

    def order = calls.filter_map { |call| call["args"].first if (call["tool"] == "terraform" && call["args"].first == "apply") || (call["tool"] == "ansible-playbook" && call["args"].exclude?("--check")) }

    it "takes it over: an import and an update in place, with what it was on the change and its page" do
      run, change = adding
      expect(change).to have_attributes(state: "waiting_for_approval", takes_over: { host => kept })
written = fake.join("files/#{root}/instance_cloudflared.tunnel.tf") # what main has: the clone is its copy
      expect(written.read).to eq(tunnel_file.content)
      expect(change.file_operations.last.last.body).to include("to = #{address}", %(id = "#{zone_id}/#{id}"))
      expect(lines(run)).to include("#{host}'s DNS record points to #{other}. This change moves it here.")
      expect(change.plan_summary["rows"]).to include("label" => "#{host}'s DNS record", "was" => "Points to another tunnel", "value" => "Points to this tunnel", "note" => "It moves in place once this tunnel serves #{host}")
      expect(change.plan_summary["effects"].map { _1["text"] }).to include("To send #{host} back, set its target in Cloudflare to #{other}")
      expect(change.plan_summary["also"]).to be_empty
    end

    it "refuses every other record, one another tunnel of the console's has, and one Terraform declares" do
      as_before = "#{host} already has a DNS record that doesn't point at this tunnel. Remove it in Cloudflare first."
      { found.merge(type: "A", content: "192.0.2.1") => as_before, found.merge(proxied: false) => as_before, found.merge(content: "app.example.net") => as_before,
        found.merge(content: ours) => "#{host} already has a DNS record that points at this tunnel. Remove it in Cloudflare first." }.each do |record, words|
        records!(host, found: [ record ])
        _run, change = adding
        expect(change).to have_attributes(state: "failed", failure: words, takes_over: {})
      end
      records!(host, found: [ found, found.merge(id: "cd" * 16) ])
      expect(adding.last.failure).to eq(as_before)

      records!(host, found: [ found ])
      { %(resource "cloudflare_record" "x" {\n  name = "shadetree"\n}\n) => true, %(module "x" {\n  routes = ["#{host}"]\n}\n) => true, %(module "x" {\n  name = "shadetree"\n}\n) => false }.each do |text, refused|
        main_has("tf-config/projects/fleet/hand.tf", text)
        _run, change = adding
        expect(change.failure).to eq(refused ? "#{host}'s DNS record is managed in tf-config/projects/fleet/hand.tf. Take it out there first." : nil), text
        change.update_columns(state: "rejected")
      end

      TunnelRead.create!(tenant: "legacy/fleet", name: "edge", state: "online", read_at: Time.current, vm: { "tunnel_id" => other[0, 36] })
      expect(adding.last.failure).to eq("#{host} already points at edge's tunnel. Remove its route there first.")
    end

    it "never lets the plan make or delete the record" do
      { %w[create] => "create", %w[delete create] => "delete and create", %w[delete] => "delete" }.each do |actions, words|
        plan_json(moving(actions:))
        expect(adding.last.failure).to eq("the plan would #{words} #{address}, which this change never does: nothing was changed")
        ChangeRequest.update_all(state: "rejected")
      end
    end

    it "serves the hostname here and is connected before the record moves", :records_steps do
      _run, change = adding
      FileUtils.rm(fake.join("calls"))
      run, change = approve_and_apply(change)
      expect(change).to have_attributes(state: "applied", failure: nil)
      expect(order).to eq(%w[playbook.yml tunnel_ready.yml apply])
      ready = tool_calls("ansible-playbook", "tunnel_ready.yml").sole
      expect(ready["args"]).to include({ tunnel_ready_hostnames: [ host ] }.to_json)
      expect(tool_calls("ansible-playbook", "playbook.yml").first["env"]["OP_WORKS_TUNNEL_CREDENTIAL"]).to eq(credential)
      expect(steps_of(change)).to eq([ "final_checks done", "update_services done", "check_tunnel done", "update_tunnel done" ])
      expect(ChangeSteps.new(change).to_a.map(&:label)).to include("Check that the tunnel is connected")
      expect_masked(run)
    end

    # TUNNEL-ORIGIN-CERT: cloudflared checks the public hostname against the app's certificate, and answers 502 for one that
    # doesn't fit. What the instance finds is ansible/tests/test_tunnel_origins.py's.
    describe "to an app whose certificate cloudflared wouldn't take" do
      let(:name) { "prod-shadetree's certificate doesn't cover #{host}. Add that name to it, then try again." }

      def looks = tool_calls("ansible-playbook", "tunnel_origins.yml")

      # The word for each look in turn, then none.
      def finds(*words)
        fake.join("found").mkpath
        words.each_with_index { |word, i| origins(word ? { host => word } : {}) && FileUtils.mv(fake.join("origins"), fake.join("found/#{i}")) }
        origins
        script = fake.join("ansible-playbook").read
        return if script.include?("found/")

        fake.join("ansible-playbook").write(script.sub(%([ "$1" = tunnel_origins.yml ] && cat), %([ "$1" = tunnel_origins.yml ] && { set -- "$1" "#{fake}"/found/*; [ -f "$2" ] && mv "$2" "#{fake}/origins"; } ; [ "$1" = tunnel_origins.yml ] && cat)))
      end

      it "is refused in its check, before he approves, saying what to do in the console's own words" do
        { "name" => name, "expired" => "prod-shadetree's certificate for #{host} has expired. Renew it, then try again.",
          "early" => "prod-shadetree's certificate for #{host} isn't valid yet. Replace it, then try again.",
          "untrusted" => "prod-shadetree's certificate for #{host} isn't one that Cloudflare Tunnel trusts. Use a public one or Cloudflare's Origin CA, with its whole chain, then try again.",
          "not_tls" => "prod-shadetree doesn't use HTTPS on port 443. Set #{host}'s origin to HTTP, or turn on HTTPS there, then try again.",
          "refused" => "prod-shadetree refuses a secure connection for #{host}. Check that it has a certificate for that name, then try again.",
          "<b>x</b>" => "prod-shadetree's certificate for #{host} couldn't be checked. Read the log, then try again." }.each do |word, words|
          origins(host => word)
          expect(adding.last).to have_attributes(state: "failed", failure: "#{words} Nothing was changed", plan_again?: true)
          ChangeRequest.update_all(state: "rejected")
        end
        expect(looks.map { _1["args"] }).to all(include("--check", "--limit", "cloudflared-vm.hostilecity.net"))
        given = JSON.parse(looks.last["args"][looks.last["args"].index("--extra-vars") + 1])
        expect(given).to eq(Maintenance.playbook_vars([ "prod-shadetree" ]).as_json)
      end

      it "is looked at with a tunnel that the same change installs too, whose instance has no record to tell a new route by" do
        change = proposed(propose([ services([ route ]), { "tunnel" => values.merge("install" => true) } ], title: "Install")).last
        given = ->(call) { call["args"].each_cons(2).filter_map { |flag, value| JSON.parse(value) if flag == "--extra-vars" && value.start_with?("{") }.reduce({}, :merge) }
        expect(looks.map { given.(_1)["cloudflare_tunnel_new"] }).to eq([ true ])
        approve_and_apply(change)
        expect(tool_calls("ansible-playbook", "playbook.yml").reject { _1["args"].include?("--check") }.map { given.(_1)["cloudflare_tunnel_new"] }).to eq([ true ])
      end

      it "waits for approval when the app doesn't answer or can't be told of, as the rule to it may not be there, and says that it looks again" do
        [ -> { origins(host => "silent") }, -> { origins("another.example.net" => "name") }, -> { answer("origins", "") },
          *[ "OP_WORKS_ORIGINS {}", "OP_WORKS_ORIGINS x" ].map { |line| -> { answer("origins", %(    "msg": #{line.to_json}\n)) } } ].zip([ true, false, false, false, false ]).each do |found, said|
          found.call
          run, change = adding
          expect(change).to have_attributes(state: "waiting_for_approval", failure: nil)
          expect(run.summary.end_with?("prod-shadetree's certificate couldn't be read yet: it is checked again before anything moves.")).to be(said)
          ChangeRequest.update_all(state: "rejected")
        end
      end

      it "isn't merged when that is so by the approval, or when nothing answers and no rule is still to come" do
        _run, change = adding
        { "name" => name, "silent" => "prod-shadetree doesn't answer on port 443. Check that its app is running and that the port is open to the tunnel, then try again." }.each do |word, words|
          origins(host => word)
          _run, change = approve_and_apply(change)
          expect(change).to have_attributes(state: "waiting_for_approval", failure: "#{words} Nothing was merged")
        end
        answer("origins", "")
        _run, change = approve_and_apply(change)
        expect(change).to have_attributes(state: "waiting_for_approval", failure: "Whether the certificates of cloudflared's new routes are right couldn't be checked. Read the log, then try again. Nothing was merged")
        expect(merge).not_to have_been_made
        expect(order).to be_empty
      end

      it "looks at the new route before the merge, though main hasn't got it" do
        _run, change = adding
        main_has("#{root}/instance_cloudflared.services.yml", services_file.content)
        seen = nil
        allow_any_instance_of(Runs::ServiceApplyJob).to receive(:origin_problems).and_wrap_original do |original, change, log, workspace, *rest|
          seen ||= workspace.join("repo/#{root}/instance_cloudflared.services.yml").read
          original.call(change, log, workspace, *rest)
        end
        stub_ci(ci_passed, head: change.head_sha)
        change.update_columns(branch: "console/change-1")
        change.approve!(actor: operator, plan_hash: change.plan_hash)
        Runs::ServiceApplyJob.perform_now(change.reload.apply_run.id)
        expect(seen).to eq(services_file([ route ]).content)
      end

      it "stops after the merge with the record and the tunnel as they were, at the step it was to start", :records_steps do
        _run, change = adding
        finds(nil, "name")
        _run, change = approve_and_apply(change)
        expect(change).to have_attributes(state: "failed", merged?: true, plan_again?: true, failure: "#{name} No route or DNS record was changed")
        expect(order).to be_empty
        expect(steps_of(change)).to eq([ "final_checks done", "update_services running" ])
      end

      it "goes on after the merge once it looked again and found it right" do
        _run, change = adding
        looks_before = looks.size
        finds(nil, nil)
        _run, change = approve_and_apply(change)
        expect(change).to have_attributes(state: "applied", failure: nil)
        expect(looks.size - looks_before).to eq(2)
      end

      it "moves no record when the role finds it wrong just before it writes, and says that in place of Ansible's recap" do
        _run, change = adding
        script = fake.join("ansible-playbook").read
        origins(host => "name")
        FileUtils.mv(fake.join("origins"), fake.join("role_origins"))
        origins
        fake.join("ansible-playbook").write(script.sub('echo "PLAY RECAP', %(if [ "$1" = playbook.yml ]; then cat "#{fake}/role_origins"; echo "cloudflared-vm.hostilecity.net : ok=9 changed=1 unreachable=0 failed=1 skipped=0" > "#{fake}/recap"; fi\n        echo "PLAY RECAP)))
        _run, change = approve_and_apply(change)
        expect(change).to have_attributes(state: "failed", failure: "#{name} The tunnel's routes are as they were")
        expect(order).to eq(%w[playbook.yml])
      end

      it "is left to after the change's rules when nothing answers before them" do
        _run, change = adding
        job = Runs::ServiceApplyJob.new
        job.instance_variable_set(:@run, change.latest_run)
        problem = ->(word) { [ Runs::OriginWork::Problem.new(hostname: host, vm: "prod-shadetree", port: 443, word:) ] }
        allow(job).to receive(:before_merge).and_yield(workspaces.join("w"))
        allow(job).to receive(:ansible_host).and_return("h")
        allow(change).to receive(:opens_reach?).and_return(true)
        allow(job).to receive(:origin_problems).and_return(problem.("silent"), problem.("name"))
        expect { job.send(:recheck_origins_unmerged!, change, change.latest_run, nil) }.not_to raise_error
        expect { job.send(:recheck_origins_unmerged!, change, change.latest_run, nil) }.to raise_error(Runs::Failure, "#{name} Nothing was merged")
        allow(job).to receive(:origin_problems).and_return(problem.("silent"))
        expect { job.send(:recheck_origins!, change, nil, nil, nil, "") }.to raise_error(Runs::Failure, /doesn't answer on port 443.*No route or DNS record was changed\z/)
      end

      # Its change stopped after the merge and was rejected, so main has the route and no change is about it.
      describe "that main has from a change that was rejected since" do
        let(:added) { route.merge("hostname" => "other.hostilecity.net", "vm" => "web-1") }
        let(:another) { "Another route on this tunnel, #{host}, isn't ready. prod-shadetree's certificate doesn't cover #{host}. Add that name to it, or remove that route, then try again." }

        before do
          main_has("#{root}/instance_cloudflared.services.yml", services_file([ route ]).content)
          main_has("#{root}/instance_cloudflared.tunnel.tf", tunnel_file([ host ]).content)
          InstanceService.find_by!(name: "cloudflared").update!(services: services([ route ]))
          records!("other.hostilecity.net")
          plan_json(tunnel_plan(records: [ "other.hostilecity.net" ], install: false))
          origins(host => "name")
        end

        # Its check, approval and apply, with main having it once it is merged.
        def through(change, routes)
          change = proposed(change).last
          return change unless change.waiting_for_approval?

          stub_ci(ci_passed, head: change.head_sha)
          change.update_columns(branch: "console/change-1")
          change.approve!(actor: operator, plan_hash: change.plan_hash)
          allow_any_instance_of(Runs::ServiceApplyJob).to receive(:merge!).and_wrap_original do |original, *args|
            original.call(*args).tap { main_has("#{root}/instance_cloudflared.services.yml", services_file(routes).content) }
          end
          Runs::ServiceApplyJob.perform_now(change.reload.apply_run.id)
          change.reload
        end

        def add_other = propose([ services([ route, added ]), { "tunnel" => tunnel.merge("routes" => [ host, "other.hostilecity.net" ]) } ], title: "Route other")

        it "stops a change of another route, saying that it isn't that one's and both ways out" do
          expect(through(add_other, []).failure).to eq("#{another} Nothing was changed")
          ChangeRequest.update_all(state: "rejected")
          origins(host => "name", "other.hostilecity.net" => "expired")
          expect(through(add_other, []).failure).to eq("web-1's certificate for other.hostilecity.net has expired. Renew it, then try again. #{another} Nothing was changed")
          ChangeRequest.update_all(state: "rejected")
          origins
          change = proposed(add_other).last
          origins(host => "name")
          expect(approve_and_apply(change).last.failure).to eq("#{another} Nothing was merged")
          ChangeRequest.update_all(state: "rejected")
          finds(nil, nil, "name")
          expect(through(add_other, [ route, added ])).to have_attributes(merged?: true, failure: "#{another} No route or DNS record was changed")
        end

        it "never stops the removal of a route, this one or another beside it, and has the role hold it back" do
          { [] => [ route ], [ route ] => [ route, added ] }.each do |left, main|
            main_has("#{root}/instance_cloudflared.services.yml", services_file(main).content)
            main_has("#{root}/instance_cloudflared.tunnel.tf", tunnel_file(main.map { _1["hostname"] }).content)
            InstanceService.find_by!(name: "cloudflared").update!(services: services(main))
            plan_json(tunnel_plan(install: false).merge("resource_changes" => []))
            FileUtils.rm_f(fake.join("calls"))
            change = through(propose([ services(left), { "tunnel" => tunnel.merge("routes" => left.map { _1["hostname"] }) } ], title: "Remove"), left)
            expect(change).to have_attributes(state: "applied", failure: nil)
            expect(looks).to be_empty
            expect(tool_calls("ansible-playbook", "playbook.yml").last["args"].join(" ")).to include('"cloudflare_tunnel_hold":true')
            expect(change.held_back).to be_empty
          end
        end

        it "says on the removal's page what the role held back and why, and whether the hostname had a route" do
          main = [ route, added ]
          main_has("#{root}/instance_cloudflared.services.yml", services_file(main).content)
          main_has("#{root}/instance_cloudflared.tunnel.tf", tunnel_file(main.map { _1["hostname"] }).content)
          InstanceService.find_by!(name: "cloudflared").update!(services: services(main))
          plan_json(tunnel_plan(install: false).merge("resource_changes" => []))
          fake.join("ansible-playbook").write(fake.join("ansible-playbook").read.sub('[ "$1" = tunnel_origins.yml ]', '[ "$1" = playbook.yml ]'))
          why = "prod-shadetree's certificate doesn't cover #{host}. Add that name to it, then use Check and approve on cloudflared's Services tab."
          { true => "#{host}'s new route was held back, so it still goes where it did. #{why}", false => "#{host} was held back, so it has no route yet. #{why}" }.each do |had, words|
            main_has("#{root}/instance_cloudflared.services.yml", services_file(main).content)
            answer("origins", %(    "msg": #{"OP_WORKS_ORIGINS #{{ problems: [ { hostname: host, problem: "name", had: } ] }.to_json}".to_json}\n))
            change = through(propose([ services([ route ]), { "tunnel" => tunnel.merge("routes" => [ host ]) } ], title: "Remove"), [ route ])
            expect(change).to have_attributes(state: "applied", held_back: { host => words })
            expect(change.latest_run.log_lines.pluck(:text)).to include(words)
          end
        end

        it "holds back in a merged removal that is tried again too, by what its first check kept, or says both ways out when nothing did" do
          job = Runs::ServiceApplyJob.new
          change = ChangeRequest.new(kind: "services", root: "apps", merge_sha: "c" * 40, files: [ { "services" => { "name" => "cloudflared" } }, { "tunnel" => { "name" => "cloudflared", "routes_before" => [ route, added ] } } ])
          left = services_file([ route ]).content
          expect(job.send(:role_told, change, left)).to include(Runs::OriginWork::HOLD)
          change.files = change.files.first(1)
          expect(job.send(:role_told, change, left)).to eq({})
          problem = Runs::OriginWork::Problem.new(hostname: host, vm: "prod-shadetree", port: 443, word: "name")
          expect(job.send(:origin_words, change, left, [ problem ])).to eq("prod-shadetree's certificate doesn't cover #{host}. Add that name to it, or remove that route, then try again.")

          main_has("#{root}/instance_cloudflared.tunnel.tf", tunnel_file([]).content)
          expect(proposed(propose([ services([]), { "tunnel" => tunnel.merge("routes" => [ host ]) } ], title: "Remove")).last.tunnel_values).to include("routes_before" => [ route ])
        end

        # Its install stopped, so nothing is served there: refused for one, Check and approve would leave every hostname down.
        it "is held back by any change on a rebuilt instance, but for the change's own, and named on its page" do
          rebuilt = ->(all) { answer("origins", %(    "msg": #{"OP_WORKS_ORIGINS #{{ problems: all.map { |hostname, problem| { hostname:, problem: } }, rebuilt: true }.to_json}".to_json}\n)) }
          rebuilt.(host => "name")
          job = Runs::ServiceProposeJob.new
          main = ChangeRequest.new(kind: "services", root: "apps", files: [ { "services" => { "name" => "cloudflared", "main" => true } } ])
          problem = ->(word, on: host) { Runs::OriginWork::Problem.new(hostname: on, vm: "prod-shadetree", port: 443, word:, rebuilt: true) }
          allow(job).to receive(:origin_problems).and_return([ problem.("name") ])
          expect(job.send(:check_origins!, main, nil, nil, nil, services_file([ route ]).content)).to eq("#{another} It will be held back.")
          expect { job.send(:recheck_origins!, main, nil, nil, nil, services_file([ route ]).content) }.not_to raise_error
          allow(job).to receive(:origin_problems).and_return([ problem.("silent") ])
          expect(job.send(:check_origins!, main, nil, nil, nil, services_file([ route ]).content)).to be_nil # served, perhaps, since the last read
          main.files = [ { "services" => { "name" => "cloudflared" } } ] # what main had isn't known
          expect(job.send(:stopping, main, services_file([ route ]).content, [ problem.("name") ])).to eq([])

          allow(job).to receive(:reported_origins).and_return([ problem.("name") ])
          expect { job.send(:refuse_reported_origins!, main, nil, services_file([ route ]).content, after: 0) }.not_to raise_error # it stopped nothing

          rebuilt.("other.hostilecity.net" => "expired")
          expect(through(add_other, []).failure).to eq("web-1's certificate for other.hostilecity.net has expired. Renew it, then try again. Nothing was changed")
          ChangeRequest.update_all(state: "rejected")
          rebuilt.(host => "name")
          fake.join("ansible-playbook").write(fake.join("ansible-playbook").read.sub('[ "$1" = tunnel_origins.yml ]', '[ "${1%.yml}" != tunnel_ready ]'))
          change = through(add_other, [ route, added ])
          expect(change).to have_attributes(state: "applied", failure: nil)
          expect(change.held_back.keys).to eq([ host ])
          expect(ServicesRequest.tunnel_on_main("apps", "cloudflared").keys).not_to include("routes_before")
        end

        # ONLINE-ONE-CHANGE's guard goes by main's file, which has the hostname whether or not its new route is held back.
        it "keeps to the sign-in that main has for a hostname that would be held back" do
          main_has("#{root}/access_control_prod-shadetree.tf", %(  apps = [\n    { hostname = "#{host}" },\n  ]\n))
          allow_any_instance_of(Runs::ServiceProposeJob).to receive(:access_read).and_return([])
          main = [ route, added ]
          main_has("#{root}/instance_cloudflared.services.yml", services_file(main).content)
          main_has("#{root}/instance_cloudflared.tunnel.tf", tunnel_file(main.map { _1["hostname"] }).content)
          InstanceService.find_by!(name: "cloudflared").update!(services: services(main))
          change = proposed(propose([ services([ route ]), { "tunnel" => tunnel.merge("routes" => [ host ]) } ], title: "Remove")).last
          expect(change).to have_attributes(state: "failed", failure: start_with("main has a sign-in for #{host} that isn't in place in Cloudflare, so it isn't brought online"))
        end

        it "stops Check and approve the same way, whose routes are all main's" do
          job = Runs::ServiceProposeJob.new
          change = ChangeRequest.new(kind: "services", root: "apps", files: [ { "services" => { "name" => "cloudflared", "main" => true } } ])
          problem = Runs::OriginWork::Problem.new(hostname: host, vm: "prod-shadetree", port: 443, word: "name")
          expect(job.send(:origin_words, change, services_file([ route ]).content, [ problem ])).to eq(another)
          expect(job.send(:only_removes_routes?, change, services_file([ route ]).content)).to be(false)
          job.instance_variable_set(:@main_before, "a: [") # can't be read: nothing is known of it
          change.files = [ { "services" => { "name" => "cloudflared" } } ]
          expect(job.send(:routes_before, change, "")).to be_nil
        end
      end

      it "asks an app that doesn't answer for longer once the change's rules are there" do
        change = adding.last
        job = Runs::ServiceApplyJob.new
        allow(change).to receive(:reach_opened?).and_return(true)
        expect(job).to receive(:origin_problems).with(change, nil, nil, nil, "", cloudflare_tunnel_tries: 12).and_return([])
        job.send(:recheck_origins!, change, nil, nil, nil, "")
      end

      it "isn't looked at over http, nor is a route's removal" do
        origins(host => "name")
        http = route.merge("scheme" => "http")
        expect(proposed(propose([ services([ http ]), { "tunnel" => values } ], title: "Route")).last).to have_attributes(state: "waiting_for_approval", failure: nil)
        expect(looks).to be_empty
      end
    end

    it "moves nothing when the tunnel isn't connected with the new route, and says so" do
      _run, change = adding
      fake.join("ansible-playbook").write(fake.join("ansible-playbook").read.sub('echo "PLAY RECAP', %(if [ "$1" = tunnel_ready.yml ]; then echo "cloudflared-vm.hostilecity.net : ok=1 changed=0 unreachable=0 failed=1 skipped=0" > "#{fake}/recap"; fi\n        echo "PLAY RECAP)))
      _run, change = approve_and_apply(change)
      expect(change).to have_attributes(state: "failed", failure: "cloudflared's tunnel isn't connected with its new route, so no DNS record was moved: #{host} still points where it did", plan_again?: true)
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "gives the way back only once Terraform's apply has started" do
      _run, change = adding
      looks = 0
      stub_request(:get, "https://api.cloudflare.com/client/v4/zones/#{zone_id}/dns_records?name=#{host}").to_return do
        looks += 1 # before the merge, then the last
        looks > 1 ? { status: 503, body: "{}" } : { status: 200, body: { result: [ found ] }.to_json, headers: { "Content-Type" => "application/json" } }
      end
      _run, change = approve_and_apply(change)
      expect(change).to have_attributes(state: "failed", merged?: true, failure: "Cloudflare didn't answer the record lookup for #{host} (HTTP 503): no DNS record was moved. Wait a moment, then try again")
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "gives the way back when the apply stops while the record moves" do
      _run, change = adding
      answer("apply_fails", "")
      _run, change = approve_and_apply(change)
      expect(change.failure).to end_with("#{host} may have moved here already: to send it back, set its target in Cloudflare to #{other}.")
    end

    it "merges nothing when the record changed since, and Plan again shows where it points now" do
      _run, change = adding
      newer = "99999999-2222-3333-4444-555555555555.cfargotunnel.com"
      records!(host, found: [ found.merge(content: newer) ])
      _run, change = approve_and_apply(change)
      expect(change).to have_attributes(state: "failed", failure: "#{host}'s DNS record changed in Cloudflare since this was planned: nothing was merged", plan_again?: true)
      expect(merge).not_to have_been_made

      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/pulls/42").to_return(status: 200, body: { state: "open", merged: false, mergeable: true, head: { ref: change.branch } }.to_json, headers: { "Content-Type" => "application/json" })
      run = Run.new
      job = Runs::ServiceProposeJob.new
      job.instance_variable_set(:@credentials, { "cloudflare" => "x" })
      job.instance_variable_set(:@run, run)
      allow(run).to receive(:beat!)
      job.send(:look_again!, change)
      expect(change.reload.takes_over.dig(host, "from")).to eq(newer)
      records!(host, found: [ found.merge(id: "cd" * 16) ])
      expect { job.send(:look_again!, change) }.to raise_error(Runs::Final, "#{host}'s DNS record was made again in Cloudflare, so this change can't go on: nothing was merged. Add the route again")
      records!(host, found: [ found.merge(content: ours) ]) # moved by an apply that stopped after it
      expect { job.send(:look_again!, change) }.not_to(change { change.reload.files })
      TunnelRead.delete_all
      expect { job.send(:look_again!, change) }.to raise_error(Runs::Failure, /hasn't been read yet/)
    end

    describe "stopped after its merge" do
      let(:instance) { Instance.find_by!(name: "cloudflared") }
      let!(:stopped) do
        _run, change = adding
        answer("apply_fails", "")
        approve_and_apply(change).last.tap { FileUtils.rm(fake.join("apply_fails")) }
      end

      # Plan again, then the record's approval and its apply, when there is one.
      def again!
        expect(stopped.reload.plan_again!(actor: operator)).to be_truthy
        proposed(stopped).last
      end

      it "says to take the route out once the record was deleted or made again, and never to reject what is merged" do
        expect(stopped).to have_attributes(state: "failed", merged?: true, stopped_takeover?: true)
        { [] => "was deleted in Cloudflare", [ found.merge(id: "cd" * 16) ] => "was made again in Cloudflare", [ found.merge(id: "cd" * 16, type: "A") ] => "isn't one that this change can move any more" }.each do |now, words|
          records!(host, found: now)
          expect(again!).to have_attributes(state: "failed", failure: "#{host}'s DNS record #{words}, so this change can't finish. Remove the route, then add it again")
        end
      end

      it "looks again before Terraform plans it, once it was approved again" do
        change = again!
        expect(change).to have_attributes(state: "waiting_for_approval", merged?: true)
        records!(host)
        plans = tool_calls("terraform", "plan").size
        _run, change = approve_and_apply(change)
        expect(change.failure).to eq("#{host}'s DNS record changed in Cloudflare since this was planned: no DNS record was moved")
        expect(tool_calls("terraform", "plan").size).to eq(plans)
      end

      it "lets a Remove of its route take its place, though no plan of its root recorded the route" do
        InstanceService.find_by!(name: "cloudflared").update!(synced_at: 1.hour.ago) # as before the merge
        records!(host, found: [ found.merge(id: "cd" * 16) ])
        plan_json(tunnel_plan(install: false))
        expect(TunnelRoute.new(instance:, operation: "add").refusal).to eq("Change ##{stopped.id} for cloudflared's services is still open.")
        removal = TunnelRoute.new(instance:, operation: "remove", params: { "route" => host })
        expect(removal).to have_attributes(refusal: nil, open_change: nil, stopped:)
        change = removal.submit!(actor: operator)
        expect(removal.errors.full_messages).to be_empty
        expect(stopped.reload).to have_attributes(state: "superseded", superseded_by: change)
        expect(AuditEvent.where(action: Audit::Actions::CHANGE_SUPERSEDED).last.changeset["state"]).to eq(%w[failed superseded])
        expect(change.tunnel_values).to include("routes" => [], "leaving" => { host => kept })

        main_has("#{root}/instance_cloudflared.tunnel.tf", Generated::TunnelFile.new(tenant: "apps", **tunnel.symbolize_keys, routes: [ host ], takeovers: { host => kept["record"] }).content)
        _run, change = proposed(change)
        expect(change).to have_attributes(state: "waiting_for_approval", failure: nil)
        expect(change.file_operations.last.last.body).not_to match(/^import|^resource/)
        expect(change.plan_summary["effects"].map { _1["text"] }).to include("#{host}'s DNS record still points to another tunnel and is left as it is").and(satisfy { |texts| texts.none?(/stops working/) })
      end

      # MOUNT-MOVE: both are one open change of the instance's services file, and each keeps what the other put on main.
      # recorded: when a plan last recorded main, before the takeover's merge or after it. None can later, once its record is gone.
      { "before the takeover" => [ -1.hour, false ], "between the takeover and the move" => [ 30.seconds, true ] }.each do |recorded, (at, route_recorded)|
        it "and a move of the instance's data each wait for the other, and neither is forgotten (main recorded #{recorded})" do
          postgres = { "app_user" => "shop", "app_databases" => [ "shop" ], "app_password" => { "secret" => "SHOP_DB_PASSWORD" } }
          stopped.update!(files: stopped.files.map { |file| file.key?("services") ? file.deep_merge("services" => { "services" => { "docker" => {}, "postgres" => postgres } }) : file })
          InstanceService.find_by!(name: "cloudflared").update!(services: services(route_recorded ? [ route ] : []).merge("docker" => {}, "postgres" => postgres), synced_at: stopped.merged_at + at)
          instance.update!(in_git: true, in_state: true, power_state: "on")
          Volume.create!(tenant: "apps", address: "module.cloudflared.data", path: "volumes/cloudflared/data.vmdk", name: "data", instance_name: "cloudflared", observed_at: Time.current, declared_gb: 40)
          ServiceSecret.put!(name: "SHOP_DB_PASSWORD", value: "a-password-for-the-shop", actor: operator)
          move = -> { MountMoveRequest.new(instance:, to: "data") }
          expect(move.call.refusal).to eq("Change ##{stopped.id} for cloudflared's services is still open.")

          # The route's removal was rejected: main still has the route.
          TunnelRoute.new(instance:, operation: "remove", params: { "route" => host }).tap { expect(_1.tap(&:valid?).errors.full_messages).to be_empty }.submit!(actor: operator).update!(state: "rejected")
          change = move.call.submit!(actor: operator)
          expect(change).to have_attributes(takes_over: {}, tunnel?: false, data_move: include("from" => nil, "to" => "data"))
          expect(change.files.first.dig("services", "services")).to include(ServiceCatalog::TUNNEL => include("routes" => [ route ]), "postgres" => postgres.merge("data_volume" => "data"))

          change.update!(state: "failed", merge_sha: "e" * 40, merged_at: 1.minute.from_now)
          removal = -> { TunnelRoute.new(instance:, operation: "remove", params: { "route" => host }) }
          expect(removal.call.refusal).to eq("Change ##{change.id} for cloudflared's services is still open.")
          change.update!(state: "applied")
          expect(ServicesRequest.new(instance:).current["postgres"]).to include("data_volume" => "data") # main's, though no plan has recorded it
          last = removal.call.submit!(actor: operator)
          expect(last.files.first.dig("services", "services", "postgres")).to include("data_volume" => "data")
          expect(last.tunnel_values).to include("routes" => [], "leaving" => { host => kept })
        end
      end

      it "doesn't take its place while it runs again" do
        removal = TunnelRoute.new(instance:, operation: "remove", params: { "route" => host })
        expect(removal).to be_valid
        request = removal.request
        allow(request).to receive(:reset_checks)
        ChangeRequest.where(id: stopped.id).update_all(state: "proposing")
        expect { expect(request.submit!(actor: operator)).to be_nil }.not_to change(ChangeRequest, :count)
        expect(request.errors.full_messages).to eq([ "Change ##{stopped.id} is running again." ])
      end

      # Any plan of its root would move the record, without saying so or looking whether the tunnel serves it.
      it "is finished by no other change of its root, before or after that one's merge, also once a Remove was rejected" do
        words = "Change ##{stopped.id} hasn't finished moving #{host} to cloudflared's tunnel: finish it first, or remove the route there"
        main_has("#{root}/instance_web.tf", Generated::Header.wrap(%(module "web" {\n}\n)))
        stub_const("Runs::ProposeJob::WORKSPACES", -> { workspaces })
        web = ChangeRequest.propose!(root: "apps", title: "Retire web in apps", kind: "retire", actor: operator, files: [ { "delete" => "#{root}/instance_web.tf" } ])
        Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
        expect(web.reload).to have_attributes(state: "failed", failure: "#{words}. Nothing was changed", plan_again?: true)

        # Approved before the takeover stopped: refused before its merge, by main's plan, or by there being none.
        approved = lambda do
          web.update_columns(state: "waiting_for_approval", failure: nil, plan_hash: "x", head_sha: "b" * 40, branch: "console/change-1", pr_number: 42)
          web.approve!(actor: operator, plan_hash: "x")
          stub_ci(ci_passed, head: "b" * 40)
          Runs::ApplyJob.perform_now(web.reload.apply_run.id)
          web.reload
        end
        expect(approved.call).to have_attributes(state: "waiting_for_approval", failure: "#{words}. Nothing was merged", approved_plan_hash: nil)
        answer("plan_exit", "1")
        expect(approved.call).to have_attributes(state: "waiting_for_approval", failure: "#{words}. Nothing was merged")
        ChangeRequest.where(id: web.id).update_all(state: "failed")
        web.update!(state: "rejected")
        web = ChangeRequest.propose!(root: "apps", title: "Retire web in apps", kind: "retire", actor: operator, files: web.files)
        Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
        expect(web.reload).to have_attributes(state: "failed", merge_sha: nil, failure: "#{words}. Nothing was changed") # no plan at all, as its import's record is gone
        answer("plan_exit", "2")

        removal = TunnelRoute.new(instance:, operation: "remove", params: { "route" => host }).submit!(actor: operator)
        expect(web.unfinished_takeover_refusal).to eq("Change ##{removal.id} takes #{host} off cloudflared's tunnel: finish it first") # never the one it replaced
        removal.update!(state: "rejected")
        expect(web.unfinished_takeover_refusal).to eq("#{host} hasn't moved to cloudflared's tunnel: remove its route there first")
        expect(removal.unfinished_takeover_refusal).to be_nil
        expect(TunnelRoute.new(instance:, operation: "remove", params: { "route" => host })).to be_valid
        removal.update!(state: "failed", merge_sha: "e" * 40, merged_at: 1.minute.from_now)
        expect(web.unfinished_takeover_refusal).to be_nil
      end
    end

    describe "stopped, with something else left to apply in the root" do
      let(:instance) { Instance.find_by!(name: "cloudflared") }
      let!(:stopped) do
        _run, change = adding
        answer("apply_fails", "")
        approve_and_apply(change).last.tap { FileUtils.rm(fake.join("apply_fails")) }
      end

      # Another change's leftover: module.web's instance, still to delete.
      def left(plan = tunnel_plan(install: false).merge("resource_changes" => [])) = fleet_plan_with("web", "delete").tap { _1["resource_changes"] += plan["resource_changes"] }

      def retire_web!
        stub_const("Runs::ProposeJob::WORKSPACES", -> { workspaces })
        main_has("#{root}/instance_web.tf", Generated::Header.wrap(%(module "web" {\n}\n)))
        change = ChangeRequest.propose!(root: "apps", title: "Retire web in apps", kind: "retire", actor: operator, files: [ { "delete" => "#{root}/instance_web.tf" } ])
        Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
        change.reload
      end

      def main_has_the_route!
        main_has("#{root}/instance_cloudflared.services.yml", services_file([ route ]).content)
        main_has("#{root}/instance_cloudflared.tunnel.tf", Generated::TunnelFile.new(tenant: "apps", **tunnel.symbolize_keys, routes: [ host ], takeovers: { host => kept["record"] }).content)
      end

      it "goes from locked to free by removing the route, whose change applies no plan", :records_steps do
        main_has_the_route!
        plan_json(left(moving))
        web = retire_web!
        expect(web.failure).to start_with("Change ##{stopped.id} hasn't finished moving #{host}")
        stopped.plan_again!(actor: operator)
        expect(proposed(stopped).last).to have_attributes(state: "failed", failure: "the plan also changes module.web.vsphere_virtual_machine.this, outside cloudflared's tunnel, and nothing else can be applied before this has finished: " \
                                                                                     "remove the route first, then add it again once the rest is applied. Nothing was changed")

        plan_json(left) # the removal's own branch has no import, and Terraform never had the record
        applies = tool_calls("terraform", "apply").size
        run, removal = proposed(TunnelRoute.new(instance:, operation: "remove", params: { "route" => host }).submit!(actor: operator))
        expect(removal).to have_attributes(state: "waiting_for_approval", failure: nil, tunnel_settled?: true)
        expect(lines(run)).to include("Terraform has nothing to do for cloudflared's tunnel: its plan isn't applied.")
        expect(run.summary).not_to include("Terraform") # what else is left isn't part of what is approved
        stub_ci(ci_passed, head: removal.head_sha)
        removal.update_columns(branch: "console/change-1")
        main_has("#{root}/instance_cloudflared.services.yml", services_file.content)
        removal.approve!(actor: operator, plan_hash: removal.plan_hash)
        FileUtils.rm(fake.join("calls"))
        Runs::ServiceApplyJob.perform_now(removal.reload.apply_run.id)
        expect(removal.reload).to have_attributes(state: "applied", failure: nil)
        expect(tool_calls("terraform", "apply")).to be_empty
        expect(applies).to eq(1) # the takeover's, which failed
        expect(order).to eq(%w[playbook.yml])
        expect(steps_of(removal)).to eq([ "final_checks done", "update_services done" ])
        expect(ChangeSteps.new(removal).to_a.map(&:state).uniq).to eq([ :done ])

        web.update!(state: "rejected")
        expect(retire_web!).to have_attributes(state: "waiting_for_approval", failure: nil)
      end

      it "lets the rest go first once the record is in place, and then only finishes" do
        main_has_the_route!
        records!(host, found: [ found.merge(content: ours) ])
        at_old = moving(importing: false) # in state: imported, its target not read back since
        plan_json(left(at_old))
        expect(retire_web!.failure).to end_with("remove the route there. Terraform has the record but not its target: delete the record in Cloudflare, then remove the route. #{host} is down until it has a record again. Nothing was changed")
        ChangeRequest.where(kind: "retire").update_all(state: "rejected")
        at_old["resource_changes"].sole["change"]["before"]["content"] = other # back at its old target
        plan_json(left(at_old))
        expect(retire_web!.failure).to end_with("remove the route there. Or set its target in Cloudflare to #{ours} yourself: Terraform has the record already, so other changes can then go on. Nothing was changed")
        ChangeRequest.where(kind: "retire").update_all(state: "rejected")

        plan_json(left)
        expect(retire_web!).to have_attributes(state: "waiting_for_approval", failure: nil)
        ChangeRequest.where(kind: "retire").update_all(state: "rejected")
        stopped.plan_again!(actor: operator)
        _run, change = proposed(stopped)
        expect(change).to have_attributes(state: "waiting_for_approval", failure: nil, tunnel_settled?: true)
        applies = tool_calls("terraform", "apply").size
        _run, change = approve_and_apply(change)
        expect(change).to have_attributes(state: "applied", failure: nil)
        expect(tool_calls("terraform", "apply").size).to eq(applies)
        expect(ChangeRequest.unfinished_takeovers([ "apps" ])).to be_empty
      end

      it "holds the root for each of two takeovers, though the first one's record is in place" do
        second = "app.hostilecity.net"
        values = tunnel.merge("name" => "edge", "tunnel_name" => "edge", "routes" => [ second ], "takeovers" => { second => kept }, "taking" => [ second ])
        edge = ChangeRequest.create!(root: "apps", title: "Route", kind: "services", state: "failed", pr_number: 43, merge_sha: "d" * 40, merged_at: Time.current, **ChangeRequest.requested_by(operator),
                                     files: [ { "services" => { "name" => "edge", "services" => services([ route.merge("hostname" => second) ]) } }, { "tunnel" => values } ])
        words = "Change ##{edge.id} hasn't finished moving #{second} to edge's tunnel: finish it first, or remove the route there"
        plan_json(left)
        web = retire_web!
        expect(web).to have_attributes(state: "waiting_for_approval", failure: nil) # neither record would move

        also = moving
        also["resource_changes"].sole["address"] = "cloudflare_record.route_app_hostilecity_net"
        plan_json(left(also))
        stub_ci(ci_passed, head: web.head_sha)
        web.update_columns(branch: "console/change-1")
        web.approve!(actor: operator, plan_hash: web.plan_hash)
        Runs::ApplyJob.perform_now(web.reload.apply_run.id)
        expect(web.reload).to have_attributes(state: "waiting_for_approval", merge_sha: nil, failure: "#{words}. Nothing was merged")
        web.update!(state: "rejected")
        expect(retire_web!).to have_attributes(state: "failed", failure: "#{words}. Nothing was changed")
      end

      %w[failed waiting_for_approval].each do |state|
        it "goes from locked to free by retiring an instance that can't be reached, whose tunnel file goes with it (its takeover #{state})" do
          stopped.update_columns(state:) # planned again meanwhile, or not
          main_has_the_route!
          main_has("#{root}/instance_cloudflared.tf", Generated::Header.wrap(%(module "cloudflared" {\n}\n)))
          stub_const("Runs::ProposeJob::WORKSPACES", -> { workspaces })
          gone = fleet_plan_with("cloudflared", "delete")
          gone["resource_changes"] += [ "random_bytes.secret", "cloudflare_zero_trust_tunnel_cloudflared.this" ].map do |resource|
            { "address" => "module.tunnel_cloudflared.#{resource}", "module_address" => "module.tunnel_cloudflared", "mode" => "managed", "type" => resource.split(".").first, "change" => { "actions" => %w[delete], "after" => nil } }
          end
          plan_json(gone)
          retire = ChangeRequest.propose!(root: "apps", title: "Retire cloudflared in apps", kind: "retire", actor: operator,
                                          files: [ { "delete" => "#{root}/instance_cloudflared.tf" }, { "delete" => "#{root}/instance_cloudflared.tunnel.tf" } ])
          Runs::ProposeJob.perform_now(Run.where(job_type: "propose").last.id)
          expect(retire.reload).to have_attributes(state: "waiting_for_approval", failure: nil)
          expect(retire.unfinished_takeovers).to be_empty # main's own plan would still move the record; without its file, none does
          retire.update_columns(branch: "console/change-1", base_sha: main_sha)
          stub_ci(ci_passed, head: retire.head_sha)
          answer("head", "c" * 40) # main, with it merged
          retire.approve!(actor: operator, plan_hash: retire.plan_hash)
          Runs::ApplyJob.perform_now(retire.reload.apply_run.id)
          expect(retire.reload).to have_attributes(failure: nil, state: "applied")
          expect(stopped.reload).to have_attributes(state: "superseded", superseded_by: retire)
          expect(AuditEvent.where(action: Audit::Actions::CHANGE_SUPERSEDED).last.changeset["state"]).to eq([ state, "superseded" ])
          expect(ChangeRequest.unfinished_takeovers([ "apps" ])).to be_empty
          plan_json(left)
          expect(retire_web!).to have_attributes(state: "waiting_for_approval", failure: nil)
        end
      end
    end

    it "isn't merged while the root has anything else to apply, or can't be planned" do
      _run, change = adding
      plan_json(tunnel_plan(other: [ "module.web.vsphere_virtual_machine.this" ], install: false))
      _run, change = approve_and_apply(change)
      expect(change).to have_attributes(state: "waiting_for_approval", merged?: false, failure: "Tenant apps has other changes to apply first (module.web.vsphere_virtual_machine.this). Nothing was merged")
      answer("plan_exit", "1")
      _run, change = approve_and_apply(change)
      expect(change).to have_attributes(state: "waiting_for_approval", failure: "main couldn't be planned (terraform plan exited with status 1): nothing was merged. Wait a moment, then approve it again")
      expect(merge).not_to have_been_made
    end

    it "says that a record here which Terraform never had stays, once its route is removed" do
      records!(host, found: [ found.merge(id: "cd" * 16, content: ours) ])
      plan_json(tunnel_plan(install: false))
      main_has("#{root}/instance_cloudflared.services.yml", services_file([ route ]).content)
      main_has("#{root}/instance_cloudflared.tunnel.tf", Generated::TunnelFile.new(tenant: "apps", **tunnel.symbolize_keys, routes: [ host ], takeovers: { host => kept["record"] }).content)
      _run, change = proposed(propose([ services, { "tunnel" => tunnel.merge("routes" => [], "leaving" => { host => kept }) } ], title: "Remove route"))
      expect(change).to have_attributes(state: "waiting_for_approval", failure: nil)
      expect(change.plan_summary["effects"].map { _1["text"] }).to include("Its DNS record stays: remove it in Cloudflare")
    end

    it "looks once more just before the apply, after the merge" do
      _run, change = adding
      lookups = 0
      stub_request(:get, "https://api.cloudflare.com/client/v4/zones/#{zone_id}/dns_records?name=#{host}").to_return do
        lookups += 1 # before the merge, then the last
        { status: 200, body: { result: [ lookups > 1 ? found.merge(content: "app.example.net") : found ] }.to_json, headers: { "Content-Type" => "application/json" } }
      end
      _run, change = approve_and_apply(change)
      expect(merge).to have_been_made
      expect(change).to have_attributes(state: "failed", failure: "#{host}'s DNS record changed in Cloudflare since this was planned: no DNS record was moved", plan_again?: true)
      expect(tool_calls("terraform", "apply")).to be_empty
    end

    it "says so when it is the console's own address, and when the console doesn't trust the tunnel yet" do
      stub_const("ENV", ENV.to_h.merge("APP_HOST" => host))
      own = "This is the console's own address. If this page stops, the change still finishes by itself"
      warning = "The console doesn't trust cloudflared's address yet: add it to TRUSTED_PROXIES and deploy first, or every visitor looks like cloudflared"
      { [ "198.51.100.0/24" ] => [ own, warning ], [ "198.51.100.0/24", "192.0.2.0/28" ] => [ own ], nil => [ own ] }.each do |trusted, said|
        allow(Rails.configuration.action_dispatch).to receive(:trusted_proxies).and_return(trusted&.map { IPAddr.new(_1) })
        _run, change = adding
        expect(change.plan_summary["effects"].map { _1["text"] } & [ own, warning ]).to match_array(said)
        change.update_columns(state: "rejected")
      end
    end

    it "forgets a takeover that a later look, before anything was pushed, doesn't find" do
      _run, change = adding
      job = Runs::ServiceProposeJob.new
      log = instance_double(RunLog, console: nil)
      job.send(:take_over!, change, workspaces, {}, log)
      expect(change.reload).to have_attributes(takes_over: {})
      expect(change.tunnel_values["takeovers"]).to be_empty
    end

    describe "removed later" do
      let(:leaving) { tunnel.merge("routes" => [], "leaving" => { host => kept }) }

      before do
        main_has("#{root}/instance_cloudflared.services.yml", services_file([ route ]).content)
        main_has("#{root}/instance_cloudflared.tunnel.tf", Generated::TunnelFile.new(tenant: "apps", **tunnel.symbolize_keys, routes: [ host ], takeovers: { host => kept["record"] }).content)
      end

      def removing = proposed(propose([ services, { "tunnel" => leaving } ], title: "Remove route"))

      it "leaves the record as it is when it points to another tunnel again" do
        plan_json(moving(actions: %w[forget], importing: false))
        _run, change = removing
        expect(change).to have_attributes(state: "waiting_for_approval", leaves_records: { host => kept.merge("kept" => true, "now" => other) })
        expect(change.file_operations.last.last.body).to include("removed {\n  from = #{address}")
        expect(change.plan_summary["rows"]).to include("label" => "#{host}'s DNS record", "was" => "Points to another tunnel", "value" => "Left as it is", "note" => other)
        expect(change.plan_summary["effects"].map { _1["text"] }).not_to include("#{host} stops working")
        plan_json(moving(actions: %w[delete], importing: false))
        ChangeRequest.update_all(state: "rejected")
        expect(removing.last.failure).to eq("the plan would delete #{address}, which this change never does: nothing was changed")
      end

      it "goes by where the record points, though Terraform made it again under another ID" do
        records!(host, found: [ found.merge(id: "cd" * 16, content: ours) ])
        plan_json(moving(actions: %w[delete], importing: false))
        _run, change = removing
        expect(change).to have_attributes(failure: nil, state: "waiting_for_approval", leaves_records: { host => kept.merge("kept" => false, "here" => true) })
      end

      it "takes a record that is gone by the apply as it was decided" do
        plan_json(moving(actions: %w[forget], importing: false))
        _run, change = removing
        records!(host)
        main_has("#{root}/instance_cloudflared.services.yml", services_file.content)
        stub_ci(ci_passed, head: change.head_sha)
        change.update_columns(branch: "console/change-1")
        change.approve!(actor: operator, plan_hash: change.plan_hash)
        Runs::ServiceApplyJob.perform_now(change.reload.apply_run.id)
        expect(change.reload).to have_attributes(state: "applied", failure: nil)
      end

      it "deletes it only while it points here, saying where it pointed" do
        records!(host, found: [ found.merge(content: ours) ])
        plan_json(moving(actions: %w[delete], importing: false))
        _run, change = removing
        expect(change).to have_attributes(failure: nil, state: "waiting_for_approval", leaves_records: { host => kept.merge("kept" => false, "here" => true) })
        expect(change.file_operations.last.last.body).not_to include("removed {")
        expect(change.plan_summary["rows"]).to include("label" => "#{host}'s DNS record", "was" => "Points to this tunnel", "value" => "Deleted", "note" => "It pointed to #{other} before", "gone" => true)

        records!(host, found: [ found ])
        _run, change = approve_and_apply(change)
        expect(change).to have_attributes(state: "waiting_for_approval", failure: "#{host}'s DNS record changed in Cloudflare since this was planned: nothing was merged. Reject the change, then remove the route again")
        expect(merge).not_to have_been_made
        change.update!(merge_sha: "c" * 40, merged_at: Time.current)
        main_has("#{root}/instance_cloudflared.services.yml", services_file.content)
        change.approve!(actor: operator, plan_hash: change.plan_hash)
        Runs::ServiceApplyJob.perform_now(change.reload.apply_run.id)
        expect(change.reload.failure).to eq("#{host}'s DNS record points to another tunnel now, which isn't what was planned: no DNS record was changed. Put its target back in Cloudflare, then Plan again")
        expect(tool_calls("terraform", "apply")).to be_empty
      end
    end

    it "keeps it with its route through later changes and a rename, and lets it go with it" do
      _run, change = adding
      change.update_columns(state: "applied", merge_sha: "c" * 40, merged_at: Time.current)
      InstanceService.find_by!(name: "cloudflared").update!(services: services([ route ]))
      instance = Instance.find_by!(name: "cloudflared")
      other_route = route.merge("hostname" => "fleet.hostilecity.net")
      with = ServicesRequest.new(instance:, services: services([ route, other_route ])).tunnel_files.sole["tunnel"]
      expect(with).to include("takeovers" => { host => kept }).and(satisfy { !_1.key?("taking") && !_1.key?("leaving") })
      without = ServicesRequest.new(instance:, services: services([ other_route ])).tunnel_files.sole["tunnel"]
      expect(without).to include("leaving" => { host => kept }).and(satisfy { !_1.key?("takeovers") })
    end
  end

  # TUNNEL-ZONES: a record of the root's own, in the route's own zone.
  describe "a route in another zone than the tunnel's" do
    let(:host) { "app.example.org" }
    let(:address) { "cloudflare_record.route_app_example_org" }
    let(:ours) { "6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10.cfargotunnel.com" }
    let(:other) { "11111111-2222-3333-4444-555555555555.cfargotunnel.com" }
    let(:other_id) { "e" * 32 }
    let(:zones) { { host => { "name" => "example.org", "id" => other_id } } }
    let(:app) { route.merge("hostname" => host) }
    let(:values) { tunnel.merge("routes" => [ host ], "zones" => zones) }
    let(:leaving) { tunnel.merge("routes" => [], "zones" => zones, "leaving" => { host => {} }) }

    before do
      catalog.entries
      allow(ServiceCatalog).to receive(:new).and_return(catalog)
      checked!("hostilecity.net" => zone_id, "example.org" => other_id)
      TunnelRead.create!(tenant: "apps", name: "cloudflared", state: "online", read_at: Time.current, vm: { "tunnel_id" => ours[0, 36] })
      main_has("#{root}/.terraform.lock.hcl", random_lock)
      main_has("#{root}/instance_cloudflared.services.yml", services_file.content)
      main_has("#{root}/instance_cloudflared.tunnel.tf", tunnel_file.content)
      InstanceService.create!(tenant: "apps", name: "cloudflared", state: "generated", services: services, commit_sha: main_sha, synced_at: Time.current)
      looked_up([])
    end

    def checked!(ids) = cloudflare_checked!(*ids.keys, ids:, account:)

    def looked_up(found) = stub_request(:get, "https://api.cloudflare.com/client/v4/zones/#{other_id}/dns_records?name=#{host}").to_return(status: 200, body: { result: found }.to_json, headers: { "Content-Type" => "application/json" })

    def on_main!
      main_has("#{root}/instance_cloudflared.services.yml", services_file([ app ]).content)
      main_has("#{root}/instance_cloudflared.tunnel.tf", Generated::TunnelFile.new(tenant: "apps", **tunnel.symbolize_keys, routes: [ host ], zones:).content)
    end

    def record_plan(actions, zone: other_id, name: "app", at: address)
      state = { "name" => name, "type" => "CNAME", "ttl" => 1, "proxied" => true, "zone_id" => zone, "content" => ours }
      change = { "actions" => actions, "before" => (state unless actions == %w[create]), "after" => (state if (actions & %w[create update]).any?) }
      made = { "address" => "module.tunnel_cloudflared.cloudflare_zero_trust_tunnel_cloudflared.this", "mode" => "managed", "type" => "cloudflare_zero_trust_tunnel_cloudflared", "values" => { "id" => ours[0, 36], "name" => "apps" } }
      main = { "prior_state" => { "values" => { "root_module" => { "child_modules" => [ { "address" => "module.tunnel_cloudflared", "resources" => [ made ] } ] } } } }
      plan_json(tunnel_plan(install: false).merge(main, "resource_changes" => [ { "address" => at, "mode" => "managed", "type" => "cloudflare_record", "change" => change } ]))
    end

    def adding = proposed(propose([ services([ app ]), { "tunnel" => values } ], title: "Route"))

    def removing = proposed(propose([ services, { "tunnel" => leaving } ], title: "Remove route"))

    def texts(change) = change.plan_summary["effects"].map { _1["text"] } - [ "The check found nothing to change on cloudflared" ]

    it "is looked up in its zone, and its record is made there" do
      record_plan(%w[create])
      run, change = adding
      expect(change).to have_attributes(state: "waiting_for_approval", failure: nil, takes_over: {})
      expect(lines(run)).to include("No DNS record in Cloudflare for #{host}.")
      expect(change.plan_summary["rows"]).to include(a_hash_including("label" => host))
      expect(change.plan_summary["also"]).to be_empty
      ChangeRequest.update_all(state: "rejected")
      record_plan(%w[create], zone: zone_id) # what the change doesn't say isn't told as if it did
      expect(adding.last.plan_summary["also"].sole).to include("address" => address, "changes" => include("name" => "zone_id", "value" => zone_id))
      ChangeRequest.update_all(state: "rejected")
      record_plan(%w[create], at: "cloudflare_record.route_x_example_org")
      expect(adding.last.failure).to include("the plan also changes cloudflare_record.route_x_example_org, outside cloudflared's tunnel")
      ChangeRequest.update_all(state: "rejected")
      looked_up([ { id: "r1", type: "A", content: "192.0.2.1", proxied: true } ])
      expect(adding.last.failure).to eq("#{host} already has a DNS record that doesn't point at this tunnel. Remove it in Cloudflare first.")
    end

    it "takes over a record there by that zone's ID, but not one that Terraform declares by its short name" do
      looked_up([ { id: "ab" * 16, type: "CNAME", name: host, content: other, proxied: true } ])
      record_plan(%w[update])
      change = adding.last
      expect(change).to have_attributes(state: "waiting_for_approval", takes_over: { host => { "record" => "#{other_id}/#{'ab' * 16}", "from" => other } })
      expect(change.file_operations.last.last.body).to include(%(zone_id = "#{other_id}"), 'name    = "app"', "import {")
      ChangeRequest.update_all(state: "rejected")
      main_has("tf-config/projects/fleet/hand.tf", %(resource "cloudflare_record" "x" {\n  name = "app"\n}\n))
      expect(adding.last.failure).to eq("#{host}'s DNS record is managed in tf-config/projects/fleet/hand.tf. Take it out there first.")
    end

    it "takes over a hostname whose short name a tunnel here has in another zone, but not one that such a file declares" do
      looked_up([ { id: "ab" * 16, type: "CNAME", name: host, content: other, proxied: true } ])
      record_plan(%w[update])
      path = "tf-config/tenants/apps/instance_edge.tunnel.tf"
      nearby = { "app.example.com" => { "name" => "example.com", "id" => "d" * 32 } }
      file = ->(routes, zones) { Generated::TunnelFile.new(tenant: "apps", **tunnel.symbolize_keys, name: "edge", tunnel_name: "edge", routes:, zones:).content }
      { file.(nearby.keys, nearby) => false, file.([ host ], zones) => true, "#{file.(nearby.keys, nearby)}# by hand\n" => true }.each do |text, refused|
        main_has(path, text)
        expect(adding.last.failure).to eq(("#{host}'s DNS record is managed in #{path}. Take it out there first." if refused)), text
        ChangeRequest.update_all(state: "rejected")
      end
    end

    it "deletes its record with it while that points here, and leaves one that points elsewhere" do
      on_main!
      looked_up([ { id: "ab" * 16, type: "CNAME", name: host, content: ours, proxied: true } ])
      record_plan(%w[delete])
      change = removing.last
      expect(change).to have_attributes(state: "waiting_for_approval", failure: nil, leaves_records: { host => { "kept" => false, "here" => true } })
      expect(change.plan_summary["rows"].sole).to include("label" => host, "value" => "Deleted")
      expect([ texts(change), change.plan_summary["also"] ]).to eq([ [ "#{host} stops working" ], [] ])
      ChangeRequest.update_all(state: "rejected")
      looked_up([ { id: "ab" * 16, type: "CNAME", name: host, content: other, proxied: true } ])
      record_plan(%w[forget])
      expect(removing.last).to have_attributes(state: "waiting_for_approval", leaves_records: { host => { "kept" => true, "now" => other } })
    end

    it "is removed only when that finishes no other route's takeover unseen, as any change" do
      on_main!
      looked_up([ { id: "ab" * 16, type: "CNAME", name: host, content: ours, proxied: true } ])
      record_plan(%w[delete])
      change = removing.last
      stub_ci(ci_passed, head: change.head_sha)
      change.update_columns(branch: "console/change-1")
      change.approve!(actor: operator, plan_hash: change.plan_hash)
      allow_any_instance_of(Runs::ServiceApplyJob).to receive(:refuse_unfinished_takeover_unmerged!).and_raise(Runs::Failure.new("refused", "another takeover first"))
      Runs::ServiceApplyJob.perform_now(change.reload.apply_run.id)
      expect(change.reload).to have_attributes(merge_sha: nil, failure: include("another takeover first"))
    end

    it "goes without its zone once the token can't edit that: its record stays, unread" do
      on_main!
      checked!("hostilecity.net" => zone_id)
      record_plan(%w[forget])
      change = removing.last
      expect(change).to have_attributes(state: "waiting_for_approval", failure: nil, leaves_records: { host => { "kept" => true, "unreached" => true } })
      expect(change.file_operations.last.last.body).to include("removed {\n  from = #{address}")
      expect(change.plan_summary["rows"]).to include("label" => "#{host}'s DNS record", "value" => "Left as it is", "note" => "The Cloudflare token can't edit example.org")
      expect(texts(change)).to eq([ "#{host} stops working" ])
      expect(a_request(:get, /dns_records/)).not_to have_been_made
      checked!("hostilecity.net" => zone_id, "example.org" => other_id) # reached again since: it stays as it was decided
      Runs::ServiceApplyJob.new.tap { _1.instance_variable_set(:@run, change.latest_run) }.send(:look_at_leaving!, change, nothing: "nothing was merged")
      expect(change.reload.leaves_records).to eq(host => { "kept" => true, "unreached" => true })
      ChangeRequest.update_all(state: "rejected")
      checked!("hostilecity.net" => zone_id)
      plan_json(tunnel_plan(install: false)) # Terraform never had it
      expect(texts(removing.last)).to eq([ "#{host} stops working", "#{host}'s DNS record stays, as the Cloudflare token can't edit example.org" ])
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

    it "deletes a record it took over only while it points at its tunnel (TUNNEL-ROUTE-TAKEOVER)" do
      main_has("#{root}/instance_cloudflared.tf", Generated::Header.wrap(%(module "cloudflared" {\n}\n)))
      main_has("#{root}/instance_cloudflared.tunnel.tf", tunnel_file.content)
      taken = { "app.hostilecity.net" => { "record" => "#{zone_id}/#{'ab' * 16}", "from" => "x" } }
      ChangeRequest.create!(root: "apps", title: "Route", kind: "services", state: "applied", merge_sha: "c" * 40, merged_at: Time.current, **ChangeRequest.requested_by(operator),
                            files: [ { "services" => { "name" => "cloudflared", "services" => services } }, { "tunnel" => tunnel.merge("routes" => [ "app.hostilecity.net" ], "takeovers" => taken) } ])
      files = [ { "delete" => "#{root}/instance_cloudflared.tf" }, { "delete" => "#{root}/instance_cloudflared.tunnel.tf" } ]
      with = lambda do |content, address: "cloudflare_record.route_app_hostilecity_net"|
        plan = retire_plan(%w[delete])
        ((plan["prior_state"] ||= {}).deep_merge!("values" => { "root_module" => {} }))["values"]["root_module"]["child_modules"] = [ *plan.dig("prior_state", "values", "root_module", "child_modules"), { "address" => "module.tunnel_cloudflared", "resources" => [
          { "address" => "module.tunnel_cloudflared.cloudflare_zero_trust_tunnel_cloudflared.this", "mode" => "managed", "type" => "cloudflare_zero_trust_tunnel_cloudflared", "values" => { "id" => "t-1", "name" => "apps" } } ] } ]
        plan["resource_changes"] << { "address" => address, "mode" => "managed", "type" => "cloudflare_record", "change" => { "actions" => [ "delete" ], "before" => { "name" => "app", "content" => content }, "after" => nil } }
        plan_json(plan)
        retire!(files).tap { ChangeRequest.where(kind: "retire").update_all(state: "rejected") }
      end
      fine = with.("t-1.cfargotunnel.com")
      expect(fine.failure).to be_nil
      expect(fine.plan_summary["effects"].map { _1["text"] }).to include("app.hostilecity.net stops working")
      expect(with.("t-9.cfargotunnel.com").failure).to eq("app.hostilecity.net's DNS record points to another tunnel now, and this retire would delete it: remove its route on cloudflared's Tunnel tab first, which leaves the record as it is. " \
                                                          "If cloudflared can't be reached, delete the record in Cloudflare and make it again with the target t-9.cfargotunnel.com instead: a new one isn't Terraform's to delete. app.hostilecity.net is down in between. Nothing was changed")
      expect(with.(nil).failure).to include("make it again with the target x instead") # imported, and its target never read back
      expect(with.("t-1.cfargotunnel.com", address: "cloudflare_record.route_other_hostilecity_net").failure).to start_with("the plan would delete cloudflare_record.route_other_hostilecity_net, which this retire never does")
      expect(fine.plan_summary["rows"]).to include(a_hash_including("label" => "app.hostilecity.net", "note" => "Its DNS record was there before this tunnel, and is deleted")).or include(a_hash_including("label" => "Hostname", "note" => "Its DNS record was there before this tunnel, and is deleted"))
      # One in another zone (TUNNEL-ZONES) goes as one the console made.
      ChangeRequest.find_by!(title: "Route").update!(files: [ { "services" => { "name" => "cloudflared", "services" => services } }, { "tunnel" => tunnel.merge("routes" => [ "app.example.org" ], "zones" => { "app.example.org" => { "name" => "example.org", "id" => "e" * 32 } }) } ])
      elsewhere = with.("t-1.cfargotunnel.com", address: "cloudflare_record.route_app_example_org")
      expect(elsewhere.failure).to be_nil
      expect(elsewhere.plan_summary["rows"].find { _1["was"] == "app.example.org" }).to eq("label" => "Hostname", "was" => "app.example.org", "value" => "Deleted", "gone" => true)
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

    it "makes no DNS record for a new route whose app's certificate is found wrong after the merge (TUNNEL-ORIGIN-CERT)" do
      content = services_file([ route ]).content
      main_has("#{root}/instance_cloudflared.services.yml", content)
      records!("shadetree.hostilecity.net")
      plan = tunnel_plan(records: [ "shadetree.hostilecity.net" ], install: false)
      plan_json(plan)
      change = approved([ services([ route ]), { "tunnel" => tunnel.merge("routes" => [ "shadetree.hostilecity.net" ]) } ], content:, plan:)
      problem = Runs::OriginWork::Problem.new(hostname: "shadetree.hostilecity.net", vm: "prod-shadetree", port: 443, word: "expired")
      allow_any_instance_of(Runs::ServiceApplyJob).to receive(:origin_problems).and_return([], [ problem ])
      _run, change = applied(change)
      expect(change).to have_attributes(state: "failed", merged?: true, failure: "prod-shadetree's certificate for shadetree.hostilecity.net has expired. Renew it, or remove that route, then try again. No route or DNS record was changed")
      expect(tool_calls("terraform", "apply") + tool_calls("ansible-playbook", "playbook.yml")).to be_empty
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
    # MAINTENANCE-JSON: and what those it routes to send.
    it "gives the role who is in maintenance, in the check and in the apply, and reads the tunnel again after it" do
      Instance.create!(tenant: "legacy/shadetree", name: "prod-shadetree", address: "module.x", in_git: true, in_state: true).then { Maintenance.create!(instance: _1, on: true, answer: { "code" => 503, "body" => "{}" }) }
      sent = { "prod-shadetree" => { "code" => 503, "body" => "e30=" } }
      answer("inventory.json", { "_meta" => { "hostvars" => { "cloudflared-vm.hostilecity.net" => { "instance_tenant" => "apps", "instance_name" => "cloudflared", "cloudflare_tunnel_tunnel_name" => "apps", "cloudflare_tunnel_routes" => [ { "hostname" => "app.example.net", "vm" => "prod-shadetree" } ] } } } }.to_json)
      main_has("#{root}/instance_cloudflared.services.yml", services_file.content)
      given = ->(play) { play["args"].each_cons(2).filter_map { |flag, value| JSON.parse(value) if flag == "--extra-vars" && !value.start_with?("@") } }
      applied(approved([ services, { "tunnel" => tunnel.merge("routes" => [], "install" => true) } ], content: services_file.content, plan: tunnel_plan))
      expect(given.(tool_calls("ansible-playbook").sole)).to eq([ { "cloudflare_tunnel_maintenance" => [ "prod-shadetree" ], "cloudflare_tunnel_maintenance_answers" => sent, "cloudflare_tunnel_renamed" => [], "cloudflare_tunnel_new" => true } ])
      expect(Run.where(job_type: "tunnel_read").sole).to have_attributes(state: "queued", parameters: { "tenant" => "apps", "instance" => "cloudflared" })
      run = Run.where(job_type: "service_check").sole # it follows the apply
      stub_const("Runs::ServiceCheckJob::WORKSPACES", -> { workspaces })
      stub_const("Runs::ServiceCheckJob::KNOWN_HOSTS", -> { workspaces.join("known_hosts") })
      Runs::ServiceCheckJob.perform_now(run.id)
      check = tool_calls("ansible-playbook").last
      expect(check["args"]).to include("--check")
      expect(given.(check).first).to include("cloudflare_tunnel_maintenance" => [ "prod-shadetree" ], "cloudflare_tunnel_maintenance_answers" => sent)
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
        expect(tool_calls("ansible-playbook").reject { _1["args"].include?("--check") }).to be_empty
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
                "image_ovf" => "/rails/storage/images/debian13-2026-w51/debian13-2026-w51.ova", "disk_label" => "disk0", "rebuild" => next_change_id.to_s }
      ChangeRequest.create!(id: write["rebuild"].to_i, root: "apps", title: "Rebuild cloudflared", kind: "rebuild", state: "applied", files: [ { "write" => write } ],
                            services_plan_hash: Runs::ServicesPlan.for(content, main_sha, nil).fingerprint, **ChangeRequest.requested_by(operator))
    end

    before do
      main_has("#{root}/instance_cloudflared.services.yml", content)
      allow(VsphereGuestinfo).to receive(:new).and_return(instance_double(VsphereGuestinfo, ipv4: Tenant.by_key("apps").pool_range.first.to_s))
    end

    def recorded!(services = services([ route ])) = InstanceService.create!(tenant: "apps", name: "cloudflared", state: "generated", services:, commit_sha: main_sha, synced_at: Time.current)

    def installed = Runs.install_services!(change: rebuild, actor: Audit::SYSTEM).tap { described_class.perform_now(_1.id) }.reload

    # What the instance said of itself goes to the one that takes its place, so only what main or an approved change says too.
    it "is told of main's hostnames alone, and of an old route only where main or a merged change led it" do
      job = described_class.new
      now = route.merge("port" => 8443)
      other = route.merge("hostname" => "app.example.net")
      read = TunnelRead.create!(tenant: "apps", name: "cloudflared")
      told = lambda do |*live|
        read.update!(vm: { "live" => { "routes" => live, "unchecked" => [], "renamed" => "", "at" => Time.current.iso8601 } })
        job.send(:routes_read, "apps", "cloudflared", [ now, other ]).fetch("cloudflare_tunnel_before")
      end
      expect(told.(other, *Array.new(400) { route.merge("hostname" => "n#{_1}.example.net") })).to eq([ other ])
      expect(told.(route)).to eq([])
      gone = route.merge("hostname" => "gone.example.net") # which main has no more
      before = ChangeRequest.create!(root: "apps", title: "Route", kind: "services", state: "applied", files: [ { "services" => { "name" => "cloudflared", "services" => services([ route, gone ]) } } ], **ChangeRequest.requested_by(operator))
      expect(told.(route)).to eq([]) # never merged
      before.update!(merge_sha: "c" * 40, merged_at: 1.day.ago)
      expect(told.(route, gone)).to eq([ route ])
      [ { "vm" => "db-1" }, { "port" => 5432 }, { "scheme" => "http" } ].each { expect(told.(route.merge(_1))).to eq([]), _1.inspect }
    end

    # TUNNEL-ORIGIN-CERT: its record of what it served is gone with its disk, and main may have a route that it never served.
    it "tells the role what the last read found served, has it hold back the rest, and says what was held back" do
      served = route.merge("hostname" => "app.example.net")
      main_has("#{root}/instance_cloudflared.services.yml", services_file([ served, route ]).content)
      rebuild.update_columns(services_plan_hash: Runs::ServicesPlan.for(services_file([ served, route ]).content, File.read(fake.join("head")).strip, nil).fingerprint)
      InstanceService.find_or_create_by!(tenant: "apps", name: "cloudflared") { _1.assign_attributes(state: "generated", services: services([ served, route ]), commit_sha: main_sha, synced_at: Time.current) }
      fake.join("ansible-playbook").write(fake.join("ansible-playbook").read.sub('[ "$1" = tunnel_origins.yml ]', '[ "$1" = playbook.yml ]'))
      given = -> { tool_calls("ansible-playbook", "playbook.yml").last["args"].each_cons(2).filter_map { |flag, value| JSON.parse(value) if flag == "--extra-vars" && value.start_with?("{") }.reduce({}, :merge) }
      expect(installed).to have_attributes(state: "succeeded")
      expect(given.call.keys).not_to include("cloudflare_tunnel_before") # it isn't known: as they were
      expect(rebuild.reload.held_back).to be_empty

      TunnelRead.create!(tenant: "apps", name: "cloudflared", vm: { "live" => { "routes" => [ served, route.merge("hostname" => "late.example.net") ], "unchecked" => [ "late.example.net" ], "renamed" => "", "at" => Time.current.iso8601 } })
      origins(route["hostname"] => "name")
      expect(installed).to have_attributes(state: "succeeded")
      expect(given.call).to include("cloudflare_tunnel_before" => [ served ])
      expect(rebuild.reload.held_back).to eq(route["hostname"] => "#{route['hostname']} was held back, so it has no route yet. prod-shadetree's certificate doesn't cover #{route['hostname']}. Add that name to it, then use Check and approve on cloudflared's Services tab.")
    end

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

    it "serves no hostname whose sign-in on main isn't in place in Cloudflare (Runs::SignInFirst)" do
      recorded!
      file = Generated::AccessControlFile.new(tenant: "apps", name: "prod-shadetree", hostnames: [ { "hostname" => route["hostname"], "allow" => "owner-only", "session" => "24h", "bypass" => [] } ])
      main_has(file.path, file.content)
      main_has("tf-config/shared.tfvars", %(cloudflare_account_id = "#{account}"\n))
      apps = ->(*domains) { stub_request(:get, "https://api.cloudflare.com/client/v4/accounts/#{account}/access/apps?per_page=50&page=1").to_return(status: 200, body: { result: domains.map { { domain: _1 } }, result_info: { total_pages: 1 } }.to_json) }
      apps.call
      expect(installed.failure_said).to eq("main has a sign-in for #{route['hostname']} that isn't in place in Cloudflare, so it isn't brought online: put apps back as it should be first, then try again. Nothing was changed")
      expect(tool_calls("ansible-playbook")).to be_empty
      apps.call(route["hostname"])
      expect(installed.state).to eq("succeeded")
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
