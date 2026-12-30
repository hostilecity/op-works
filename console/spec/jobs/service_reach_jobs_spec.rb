require "rails_helper"

# A service, or an instance with one, and the rules it needs in one change (SERVICE-REACH): both plans under one approval, the rules
# applied first, and what is left when a part fails. Against stand-ins for git, terraform and Ansible.
RSpec.describe "Changes that open what a service must reach" do
  include_context "terraform stand-ins"
  include ReachPlans

  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:rules_file) { "tf-config/projects/network/access_tenant_shop.tf" }
  let(:services_file) { "tf-config/tenants/shop/instance_queue-1.services.yml" }
  let(:aliases) { %w[Debian Docker_apt Docker_Hub CloudFront] }

  let!(:instance) do
    new_tenant!("shop", posture: "protected", root_written: true, interface_identifier: "opt8")
    Instance.create!(tenant: "shop", name: "queue-1", address: "module.queue-1", in_git: true, in_state: true, network: "tenant", dns_name: "queue-1.example.net", family: "debian13", observed_at: Time.current)
  end

  def opnsense_has(*names) = stub_request(:get, %r{\Ahttps://opnsense\.lan/api/firewall/alias/search_item}).to_return(status: 200, body: { rows: names.map { { name: _1, type: "host", content: "x" } } }.to_json)

  def recap(changed: 0, failed: 0) = answer("recap", "queue-1.example.net : ok=9 changed=#{changed} unreachable=0 failed=#{failed} skipped=0")

  def network_plan(json) = answer("network.json", json.to_json)

  def main_has(change)
    change.file_operations.each { |_, file| FileUtils.mkdir_p(fake.join("files", File.dirname(file.path))) && fake.join("files", file.path).write(file.content) }
  end

  def install(ticked: %w[debian-80-tcp docker-s-packages-443-tcp docker-hub-443-tcp docker-hub-s-downloads-443-tcp])
    ServicesRequest.install(instance:, service: "docker", reach: ticked.index_with { { "on" => "1" } }).submit!(actor: operator)
  end

  def perform(type, job) = Run.where(job_type: type).order(:id).last.tap { job.perform_now(_1.id) }.reload

  def propose(change)
    network_plan(rules_plan(change)) unless fake.join("network.json").exist?
    perform("service_propose", Runs::ServiceProposeJob).tap { change.reload }
  end

  # Approved, and applied from main with it merged.
  def apply(change, ansible: change.head_sha)
    main_has(change)
    answer("head", ansible) # the stand-in's ansible/ tree
    expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
    perform("service_apply", Runs::ServiceApplyJob).tap { change.reload }
  end

  # Each tool that did something, in order: what was applied where.
  def done = calls.filter_map { |call| if call["tool"] == "terraform" && call["args"].first == "apply" then call["dir"][%r{tf-config/.*}] elsif call["tool"] == "ansible-playbook" && call["args"].exclude?("--check") then "play" end }

  before do
    StoredCatalog.record!(catalog:, commit_sha: main_sha)
    aliases.each { OpnsenseAlias.create!(name: _1, alias_type: "host", seen_at: Time.current) }
    opnsense_has(*aliases)
    Integration.transaction { Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator) }
    FileUtils.mkdir_p([ fake.join("files/ansible"), fake.join("files/tf-config/projects/network"), fake.join("files/tf-config/tenants/shop") ])
    answer("inventory.json", { "_meta" => { "hostvars" => { "queue-1.example.net" => { "instance_tenant" => "shop", "instance_name" => "queue-1" } } } }.to_json)
    recap
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- "$(basename "$0")" "$@")
    { "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => %(echo "PLAY RECAP ****"; cat "#{fake}/recap"; echo),
      "terraform" => <<~SH }.each do |tool, body|
        case "$PWD" in *projects/network) here=network ;; *) here=plan ;; esac
        case "$1" in
          init) echo "Terraform has been successfully initialized!" ;;
          plan) echo "Plan of $here."; exit 2 ;;
          show) cat "#{fake}/$here.json" ;;
          apply) [ -f "#{fake}/$here.fails" ] && exit 1; echo "Apply complete!" ;;
        esac
      SH
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    [ Runs::ServiceProposeJob, Runs::ServiceApplyJob ].each do |job|
      { WORKSPACES: "", PLUGIN_CACHE: "plugins", PROVIDER_PACKAGES: "packages", KNOWN_HOSTS: "known_hosts" }.each { |name, dir| stub_const("#{job}::#{name}", -> { dir.empty? ? workspaces : workspaces.join(dir) }) }
    end
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(status: 201, body: { number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }.to_json, headers: { "Content-Type" => "application/json" })
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(status: 200, body: { merged: true, sha: "c" * 40 }.to_json, headers: { "Content-Type" => "application/json" })
  end

  describe "a service" do
    it "is proposed with its rules in one pull request, checked and planned together, and applied after them" do
      change = install
      expect(change.recorded_paths).to eq([ services_file, rules_file ])
      run = propose(change)
      expect([ run.failure_said, change.state ]).to eq([ nil, "waiting_for_approval" ])
      expect(tool_calls("git", "add").sole["args"]).to eq([ "add", "--", services_file, rules_file ])
      plan = tool_calls("terraform", "plan").sole
      expect(plan["dir"]).to end_with("roots/network/repo/tf-config/projects/network")
      expect(plan["env"]).to include("TF_VAR_opnsense_api_key").and(satisfy { _1.keys.grep(/vsphere|cloudflare/).empty? })
      expect(a_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").with { JSON.parse(_1.body)["body"].include?("Also allows tenant `shop` to `Debian` on 80/TCP, tenant `shop` to `Docker_apt` on 443/TCP") }).to have_been_made
      expect(change.plan_hash).not_to eq(Runs::ServicesPlan.for(change.files.first["services"]["content"], "a", nil).fingerprint)
      stub_ci(ci_passed, branch: change.branch)
      run = apply(change)
      expect([ run.failure_said, change.state, change.reach_opened? ]).to eq([ nil, "applied", true ])
      expect(done).to eq([ "tf-config/projects/network", "play" ])
      expect(lines(run)).to include("Applied tf-config/projects/network: 4 rules added.")
      expect(ServiceReach.new(tenant: Tenant.by_key("shop"), catalog:, services: { "docker" => {} }).open).to be_empty
      expect(TenantAccessRequest.new(tenant: Tenant.by_key("shop")).refusal).to be_nil
    end

    it "records the rules as its first step", :records_steps do
      change = install
      propose(change)
      stub_ci(ci_passed, branch: change.branch)
      apply(change)
      expect(steps_of(change)).to eq([ "final_checks done", "allow_reach done", "update_services done" ])
      expect(ChangeSteps.new(change).to_a.map(&:label)).to eq([ "Final checks", "Allow what it must reach", "Update queue-1's services" ])
    end

    it "installs without the rules that weren't ticked, as before, and asks for nothing of OPNsense then" do
      change = install(ticked: [])
      expect([ change.files.size, change.reach ]).to eq([ 1, nil ])
      propose(change)
      expect(change).to have_attributes(state: "waiting_for_approval", plan_hash: Runs::ServicesPlan.for(change.files.first["services"]["content"], File.read(fake.join("head")).strip, nil).fingerprint)
      expect(tool_calls("terraform")).to be_empty
      expect(a_request(:get, /opnsense/)).not_to have_been_made
    end

    it "is refused when the network plan does anything that the approval doesn't list, or not all that it does" do
      other = { "address" => %(module.access_tenant_other.opnsense_firewall_filter.egress["e00000a"]), "mode" => "managed", "type" => "opnsense_firewall_filter", "change" => { "actions" => [ "create" ], "after" => {} } }
      refused = lambda do |&plan|
        change = install
        network_plan(plan.call(change))
        propose(change)
        change.failure.tap { change.update_columns(state: "rejected") }
      end
      expect(refused.() { rules_plan(_1, other) }).to start_with(%(the plan would also create module.access_tenant_other.opnsense_firewall_filter.egress["e00000a"], which this change doesn't list))
      expect(refused.() { |change| rules_plan(change).tap { _1["resource_changes"].last["change"]["after"]["filter"]["destination"]["net"] = "any" } }).to include("which this change doesn't list")
      expect(refused.() { |change| rules_plan(change).tap { _1["resource_changes"].first["change"]["after"]["filter"]["destination"]["port"] = "" } }).to include("which this change doesn't list")
      expect(refused.() { |change| rules_plan(change).tap { _1["resource_changes"].first["change"]["actions"] = %w[delete create] } }).to include("the plan would also delete and create")
      expect(refused.() { |change| rules_plan(change).merge("output_changes" => { "x" => { "actions" => [ "create" ] } }) }).to include("change the output x")
      expect(refused.() { |change| rules_plan(change).merge("deferred_changes" => [ { "resource_change" => { "address" => "module.x.y.z" } } ]) }).to include("the plan would also do more than it says (deferred changes: module.x.y.z)")
      expect(refused.() { |change| rules_plan(change).merge("complete" => false) }).to eq("Terraform left some of it for a later plan: nothing was changed")
      expect(refused.() { |change| rules_plan(change, only: change.reach_rules.drop(1)) }).to start_with("the plan doesn't add the rule to Debian: nothing was changed")
    end

    it "asks again when either plan isn't the one approved, with nothing applied, and can't be rejected once it is merged" do
      change = install
      propose(change)
      stub_ci(ci_passed, branch: change.branch)
      network_plan(rules_plan(change).tap { _1["resource_changes"].first["change"]["after"]["description"] = "other words" })
      expect(apply(change).failure_reason).to eq("needs_approval")
      expect(change).to have_attributes(state: "waiting_for_approval", merged?: true, reach_opened?: false)
      expect(done).to be_empty
      expect(change.reject!(actor: operator)).to be(false)
      expect(ChangeRequest.pending_tenant_access("shop")).to eq(change)
      expect(apply(change, ansible: "f" * 40).failure_reason).to eq("needs_approval") # the same rules, and another role
      expect([ done, change.reach_opened? ]).to eq([ [], false ])
      apply(change, ansible: "f" * 40)
      expect(change.state).to eq("applied")
    end

    it "starts nothing else when the rules fail, and says so" do
      change = install
      propose(change)
      stub_ci(ci_passed, branch: change.branch)
      answer("network.fails", "")
      apply(change)
      expect(change).to have_attributes(state: "failed", reach_opened?: false, untouched?: false)
      expect(done).to eq([ "tf-config/projects/network" ])
      expect(ChangePage.new(change).notice.now).to eq("It failed partway, so the firewall may be partly changed.")

      # Tried again, the ones that were made are there: only the rest is added.
      fake.join("network.fails").delete
      network_plan(rules_plan(change, only: change.reach_rules.drop(2)).tap do |json|
        there = change.reach_rules.first(2).map { { "address" => %(module.access_tenant_shop.opnsense_firewall_filter.egress["#{_1['id']}"]), "mode" => "managed", "type" => "opnsense_firewall_filter", "values" => {} } }
        json["prior_state"]["values"]["root_module"]["child_modules"] = [ { "address" => "module.access_tenant_shop", "resources" => there } ]
      end)
      expect(change.plan_again!(actor: operator)).to be(true)
      propose(change)
      apply(change)
      expect(change).to have_attributes(state: "applied", reach_opened?: true)
    end

    it "keeps the rules when the service fails, and tries only it again" do
      change = install
      propose(change)
      stub_ci(ci_passed, branch: change.branch)
      recap(failed: 1)
      apply(change)
      expect(change).to have_attributes(state: "failed", reach_opened?: true, planned_roots: [ "shop" ])
      expect(TenantAccessRequest.new(tenant: Tenant.by_key("shop")).refusal).to be_nil # the rules are settled: they can be changed
      recap
      expect(change.plan_again!(actor: operator)).to be(true)
      fake.join("calls").delete
      propose(change)
      apply(change)
      expect(change.state).to eq("applied")
      expect(done).to eq([ "play" ])
    end

    it "is refused, naming the alias, when OPNsense doesn't have it any more: before the pull request, and before the merge" do
      change = install
      opnsense_has("Debian", "Docker_apt")
      propose(change)
      expect(change).to have_attributes(state: "failed", pr_number: nil, failure: "OPNsense has no aliases Docker_Hub and CloudFront any more: make them again first; nothing was pushed")
      expect(OpnsenseAlias.present.pluck(:name)).to contain_exactly("Debian", "Docker_apt")

      opnsense_has(*aliases)
      aliases.each { OpnsenseAlias.find_by!(name: _1).update!(missing_since: nil) }
      change = install
      network_plan(rules_plan(change))
      propose(change)
      expect(change).to have_attributes(state: "waiting_for_approval", reach_refusal: nil)
      stub_ci(ci_passed, branch: change.branch)
      opnsense_has(*(aliases - [ "CloudFront" ]))
      apply(change)
      expect(change).to have_attributes(state: "waiting_for_approval", merged?: false, failure: "OPNsense has no alias CloudFront any more: make it again first; nothing was merged")
      expect(done).to be_empty
      expect(change.reach_refusal).to eq("OPNsense has no alias CloudFront any more. Make it again and sync, or reject this change.")
      expect(ChangePage.new(change).blocked).to eq(change.reach_refusal)
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(false)
      expect(change.reject!(actor: operator)).to be(true)
      expect(ChangeRequest.tenant_access_state("shop")).to be_nil # no rule is left
    end

    it "says when OPNsense can't be asked or isn't set up" do
      change = install
      stub_request(:get, /opnsense/).to_timeout
      propose(change)
      expect(change.failure).to end_with("nothing was pushed")
      allow_any_instance_of(Integration).to receive(:set_up?).and_wrap_original { |original| original.receiver.provider != "opnsense" && original.call }
      change = install
      propose(change)
      expect(change.failure).to eq("OPNsense is not set up in Settings, Integrations: this change adds rules")
      allow_any_instance_of(Integration).to receive(:set_up?).and_return(true)
      allow_any_instance_of(Integration).to receive(:credential).and_wrap_original { |original| original.receiver.provider == "opnsense" ? raise(CredentialBox::Unreadable) : original.call }
      propose(change = install)
      expect(change.failure).to eq("a saved credential can't be opened by this worker: test the integrations in Settings")
    end

    it "waits for a change of the network rules that was started before it, and one started later for it, until its rules are in" do
      change = install
      propose(change)
      stub_ci(ci_passed, branch: change.branch)
      access = ChangeRequest.new(root: "network", kind: "access", title: "Change tenant other's rules", state: "applying", approved_plan_hash: "a" * 64, files: [ { "delete" => "tf-config/projects/network/access_tenant_other.tf" } ], **ChangeRequest.requested_by(operator))
      access.target_path = access.files.first["delete"]
      access.save!(validate: false)
      earlier = Run.create!(job_type: "apply", root: "network", state: "running", parameters: { "root" => "network", "change_request" => access.id }, started_at: Time.current, heartbeat_at: Time.current, **Run.starter_columns(operator))
      run = apply(change)
      expect(run).to have_attributes(state: "running", summary: "Waiting for #{earlier.title}, started earlier, to end first.")
      job = Runs::ApplyJob.new
      later = Run.create!(job_type: "apply", root: "network", state: "running", parameters: { "root" => "network", "change_request" => access.id }, **Run.starter_columns(operator))
      earlier.update_columns(state: "succeeded")
      expect(job.send(:earlier_apply, access, later)).to eq(run)
      change.reach_opened!
      expect(job.send(:earlier_apply, access, later)).to be_nil
    end
  end

  # The rules, then the instance, then its services (Runs::ServiceInstallJob, in a run of its own).
  # Main has the rules of both once both are merged, so each plan would be refused for the other's, and neither can be rejected.
  describe "beside another tenant's change that main has and whose rules aren't in place" do
    let!(:other) do
      new_tenant!("depot", posture: "protected", root_written: true, interface_identifier: "opt9")
      Instance.create!(tenant: "depot", name: "crate-1", address: "module.crate-1", in_git: true, in_state: true, network: "tenant", dns_name: "crate-1.example.net", family: "debian13", observed_at: Time.current)
    end

    def other_change
      ServicesRequest.install(instance: other, service: "docker", reach: { "debian-80-tcp" => { "on" => "1" } }).submit!(actor: operator).tap do |change|
        change.update_columns(state: "waiting_for_approval", plan_hash: "a" * 64, head_sha: "b" * 40, pr_number: 43, branch: "change/other", plan_run_id: nil)
      end
    end

    # As it was approved, just before it is merged.
    def last_look(change)
      job = Runs::ServiceApplyJob.new
      change.update_columns(state: "applying", approved_plan_hash: "a" * 64, approved_head_sha: "b" * 40)
      job.send(:recheck_reach!, change, nil)
    end

    { "whose apply failed" => { state: "failed", failure: "terraform exited with status 1" }, "that waits for a new approval" => { state: "waiting_for_approval" } }.each do |words, columns|
      it "isn't merged after one #{words}, says which comes first, and goes on once that is done" do
        change = install
        propose(change)
        stub_ci(ci_passed, branch: change.branch)
        first = other_change
        expect(change.reach_refusal).to be_nil # neither is on main
        first.update_columns(**columns, merge_sha: "d" * 40, merged_at: Time.current)
        expect(change.reach_refusal).to eq("Finish change ##{first.id} first: its firewall rules aren't in place yet.")
        expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(false)
        expect { last_look(change) }.to raise_error(Runs::Failure, "finish change ##{first.id} first: its firewall rules aren't in place yet; nothing was merged")
        expect(change.reload).to have_attributes(state: "waiting_for_approval", merged?: false)
        expect(first.reach_refusal).to be_nil # the first of them can always go on

        first.reach_opened!
        expect(change.reach_refusal).to be_nil
        apply(change)
        expect(change.state).to eq("applied")
      end
    end

    it "waits for one being applied rather than refusing the approval, but isn't merged beside it" do
      change = install
      propose(change)
      first = other_change
      first.update_columns(state: "applying", merge_sha: "d" * 40, merged_at: Time.current, approved_plan_hash: "a" * 64, approved_head_sha: "b" * 40, approved_by_label: "operator@example.com", approved_at: Time.current)
      expect(change.reach_refusal).to be_nil
      expect { last_look(change) }.to raise_error(Runs::Failure, /\Afinish change ##{first.id} first/)
    end

    it "names it when the plan holds its rules" do
      first = other_change
      first.update_columns(state: "failed", merge_sha: "d" * 40, merged_at: Time.current)
      change = install
      network_plan(rules_plan(change, *rules_plan(first)["resource_changes"]))
      propose(change)
      expect(change).to have_attributes(state: "failed", failure: "finish change ##{first.id} first: its firewall rules aren't in place yet, then try again; nothing was changed")
    end

    it "holds back a change that may add no rule, a move and a rename too, but not one of rules alone" do
      first = other_change
      first.update_columns(state: "failed", merge_sha: "d" * 40, merged_at: Time.current)
      another = ->(**columns) { ChangeRequest.new(root: "network", title: "x", state: "waiting_for_approval", files: [ { "tenants" => { "tenant" => "shop", "step" => "drop" } } ], **columns).rules_first }
      expect([ another.(kind: "tenant"), another.(kind: "access_migrate"), another.(kind: "access") ]).to eq([ first, first, nil ])
      expect(ChangeRequest.open_on([ "network" ])).to include(first)
      first.reach_opened!
      expect(ChangeRequest.open_on([ "network" ])).not_to include(first)
      expect(another.(kind: "tenant")).to be_nil
      expect(%w[move tenant access rename].map { ChangeReach.rules_first_words(ChangeRequest.new(id: 7, kind: _1)) }.tally.values).to eq([ 2, 2 ])
    end
  end

  describe "a request with a service" do
    let(:write) { { "write" => { "name" => "web-1", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" } } }

    def request_it
      files, reach = ServiceReach.new(tenant: Tenant.by_key("shop"), catalog:, services: { "docker" => {} }, form: { "docker-hub-443-tcp" => { "on" => "1" }, "debian-80-tcp" => { "on" => "1" } }).change_parts
      ChangeRequest.propose!(root: "shop", title: "Request web-1 in shop with docker", actor: operator, reach:, files: [ write, { "services" => { "name" => "web-1", "services" => { "docker" => {} } } }, *files ])
    end

    before do
      plan_json(fleet_plan_with("web-1", "create"))
      FileUtils.cp_r(Rails.root.join("../ansible/roles"), fake.join("files/ansible/roles")) # its summary reads the catalog of what was planned
      stub_const("Runs::ProposeJob::WORKSPACES", -> { workspaces })
    end

    def propose(change)
      network_plan(rules_plan(change))
      perform("propose", Runs::ProposeJob).tap { change.reload }
    end

    def apply(change)
      main_has(change)
      answer("head", "c" * 40)
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
      perform("apply", Runs::ApplyJob).tap { change.reload }
    end

    it "applies the rules, then the instance, then has its services installed, under one approval" do
      change = request_it
      run = propose(change)
      expect([ run.failure_said, change.state ]).to eq([ nil, "waiting_for_approval" ])
      expect(run.summary).to start_with("network: 2 to add").and include("shop: ")
      expect(change.plan_facts["also"].map { _1["root"] }.uniq).not_to include("network") # the page says the rules by themselves
      stub_ci(ci_passed, branch: change.branch)
      run = apply(change)
      expect([ run.failure_said, change.state, change.reach_opened? ]).to eq([ nil, "applied", true ])
      expect(done).to eq(%w[tf-config/projects/network tf-config/tenants/shop])
      expect(Run.where(job_type: "service_install").count).to eq(1)
    end

    # POSTGRES-LISTEN: the instance has no record until a plan of its root sees it, and its port is exposed then.
    it "opens a new instance's PostgreSQL to the rail in front, and exposes its port once the instance has its record" do
      files, reach = PostgresUse.asked_parts(tenant: railed_tenant!("web", "protected", "private"), rail: TenantRail.by_key("web/private"), name: "db-9", host: "db-9.example.net", parts: [ [], nil ])
      made = write["write"].merge("name" => "db-9", "rail" => "private")
      change = ChangeRequest.propose!(root: "web", title: "Request db-9 in web", actor: operator, reach:, files: [ { "write" => made }, *files ])
      expect([ PostgresUse.stale(change), change.use, change.tap { _1.merge_sha = "c" * 40 }.reach_opened! && change.merged_reject_refusal ]).to eq([ nil, nil, nil ]) # a request that failed may be rejected
      expect(PostgresUse.stale(change.dup.tap { _1.reach = change.reach.deep_dup.tap { |held| held["port"].delete("front") } })).to eq("the rails of web changed since this was planned")
      change.update_columns(state: "applied", merge_sha: "c" * 40, merged_at: Time.current)
      instance = on_rail!(Tenant.find_by!(key: "web"), "db-9", "private")
      2.times { PostgresUse.made!(instance, change) }
      expect(instance.port_exposures.sole).to have_attributes(name: "postgres", ports: [ "5432" ])
      expect(PostgresUse.made!(instance, nil)).to be_nil
    end

    describe "whose PostgreSQL other instances may use" do
      let(:change) do
        files, reach = PostgresUse.asked_parts(tenant: Tenant.by_key("shop"), rail: Tenant.by_key("shop").rail_for(nil), name: "web-1", host: "web-1.example.net", parts: [ [], nil ])
        ChangeRequest.propose!(root: "shop", title: "Request web-1 in shop", actor: operator, reach:, files: [ write, *files ])
      end

      def exposed = PortExposure.joins(:instance).where(instances: { tenant: "shop", name: "web-1" }).pluck(:name, :ports)

      def seen
        run = Run.create!(job_type: "plan", root: "shop", parameters: { "root" => "shop" }, **Run.starter_columns(operator))
        Runs::InstanceSync.new(run:, tenant: "shop", plan: Runs::TerraformPlan.parse(fleet_plan_with("web-1", "update").to_json), now: Time.current).call
      end

      before do
        propose(change)
        stub_ci(ci_passed, branch: change.branch)
      end

      it "has its port exposed by its apply, when a plan saw it before that was done: one that stopped, and was tried again" do
        change.update_columns(state: "failed", merge_sha: "c" * 40, merged_at: Time.current)
        seen
        expect(exposed).to eq([]) # it isn't applied yet
        main_has(change)
        change.plan_again!(actor: operator)
        propose(change)
        apply(change)
        expect([ change.failure, change.state, exposed ]).to eq([ nil, "applied", [ [ "postgres", [ "5432" ] ] ] ])
      end

      it "has its port exposed by the first plan that sees it, once it is applied" do
        apply(change)
        expect([ change.failure, change.state, exposed ]).to eq([ nil, "applied", [] ])
        seen
        expect(exposed).to eq([ [ "postgres", [ "5432" ] ] ])
      end
    end

    it "makes no instance when the rules fail, and keeps them when the instance fails", :records_steps do
      change = request_it
      propose(change)
      stub_ci(ci_passed, branch: change.branch)
      answer("network.fails", "")
      apply(change)
      expect([ change.state, change.reach_opened?, done ]).to eq([ "failed", false, [ "tf-config/projects/network" ] ])
      fake.join("network.fails").delete
      change.plan_again!(actor: operator)
      propose(change)
      answer("plan.fails", "")
      apply(change)
      expect([ change.state, change.reach_opened? ]).to eq([ "failed", true ])
      expect(steps_of(change).last(2)).to eq([ "allow_reach done", "create_instance running" ])
      fake.join("plan.fails").delete
      fake.join("calls").delete
      change.plan_again!(actor: operator)
      propose(change)
      apply(change)
      expect([ change.state, done ]).to eq([ "applied", [ "tf-config/tenants/shop" ] ])
    end

    it "isn't pushed when main has the rules by then, nor when another tenant's rules come with them" do
      change = request_it
      fake.join("files", rules_file).write(change.file_operations.last.last.content)
      propose(change)
      expect(change.failure).to eq("main already has these rules for tenant shop: make the change again. Nothing was pushed")
      files, reach = ServiceReach.new(tenant: Tenant.by_key("shop"), catalog:, services: { "docker" => {} }, form: { "debian-80-tcp" => { "on" => "1" } }).change_parts
      bad = ->(files, reach, kind: "request") { ChangeRequest.new(root: "shop", kind:, title: "x", files: [ write, *files ], reach:, **ChangeRequest.requested_by(operator)).tap(&:validate).errors[:reach] }
      expect(bad.(files, reach)).to be_empty
      expect(bad.(files, nil)).to eq([ "must be the rules its files add" ])
      expect(bad.([], reach)).to eq([ "must be the rules its files add" ])
      expect(bad.(files, { "rules" => reach["rules"].map { _1.merge("id" => "e123456") } })).to eq([ "must be the rules its files add" ])
      expect(bad.(files, reach, kind: "resize")).to include("is for a service's change or a request")
    end
  end

  # Fleet Security's API is on an instance in another tenant, which takes traffic from this one (owner, 2026-12-27).
  describe "one rule in the network project's plan" do
    # Real changes: what the console records, against what the files they write would make.
    let(:change) { install(ticked: %w[docker-hub-443-tcp]) }
    let(:agent) do
      new_tenant!("fleet", posture: "protected", root_written: true, interface_identifier: "opt10")
      fleet = Instance.create!(tenant: "fleet", name: "fleet-1", address: "module.fleet-1", in_git: true, in_state: true, network: "tenant", dns_name: "fleet-1.example.net", family: "debian13", observed_at: Time.current)
      PortExposure.create!(instance: fleet, name: "https", ports: [ "443", "8000:9000" ], protocol: "TCP/UDP")
      Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet-1.example.net", dashboard_url: "https://fleet.example.com" }, secret: "svc_#{'a' * 20}.#{'s' * 43}", actor: operator) }
      stub_fleet_releases(url: "https://fleet-1.example.net", tags: %w[0.3.0])
      ServicesRequest.install(instance:, service: "fleet_agent", reach: { "fleet-security-443-tcp" => { "on" => "1" }, "debian-80-tcp" => { "on" => "1" } }).submit!(actor: operator)
    end

    def rule_of(change, tenant) = change.reach_rules.find { _1["tenant"] == tenant }.then { Runs::ReachWork::ReachRule.new(_1, change.tenant_access_for(tenant)) }

    def made(address, after, actions: %w[create], unknown: {}) = { "address" => address, "change" => { "actions" => actions, "after" => after, "after_unknown" => unknown } }

    def parts(change, tenant) = rules_plan(change)["resource_changes"].select { _1["address"].start_with?("module.access_tenant_#{tenant}.") }.map { [ _1["address"], _1.dig("change", "after") ] }

    # Each way to be another rule than the one said.
    def turned(rule)
      { "source any" => %w[filter source net any], "inverted source" => [ "filter", "source", "invert", true ], "a source port" => %w[filter source port 53], "another destination" => %w[filter destination net any],
        "inverted destination" => [ "filter", "destination", "invert", true ], "any port" => [ "filter", "destination", "port", "" ], "any protocol" => %w[filter protocol any], "outwards" => %w[filter direction out],
        "a block" => %w[filter action block], "another interface" => [ "interface", "interface", [ "opt99" ] ], "one more interface" => [ "interface", "interface", %w[opt8 opt99] ], "every other interface" => [ "interface", "invert", true ] }
        .transform_values { |(*path, last, value)| rule.deep_dup.tap { |copy| copy.dig(*path)[last] = value } }
    end

    it "is an outbound one only from its tenant, on its interface, to the alias, on the port and protocol said" do
      outward = rule_of(change, "shop")
      address, rule = parts(change, "shop").sole
      expect(outward.makes?(made(address, rule, unknown: { "id" => true }))).to be(true)
      expect(turned(rule).select { |_, other| outward.makes?(made(address, other)) }.keys).to be_empty
      expect(outward.makes?(made(address, rule, unknown: { "filter" => { "destination" => { "invert" => true } } }))).to be(false)
      expect(outward.makes?(made(address, rule, actions: %w[update]))).to be(false)
    end

    it "is an inbound one only from the tenant said, to the instance's own alias and the exposed ports" do
      inward = rule_of(agent, "fleet")
      (address, rule), (host, own_host), (port, own_port) = parts(agent, "fleet")
      expect([ own_host["content"], own_port["content"] ]).to eq([ [ "fleet-1.example.net" ], [ "443", "8000:9000" ] ])
      expect([ made(address, rule), made(host, own_host), made(port, own_port) ]).to all(satisfy { inward.makes?(_1) })
      expect(turned(rule).select { |_, other| inward.makes?(made(address, other)) }.keys).to be_empty
      expect([ made(host, own_host.merge("content" => [ "10.0.0.0/8" ])), made(host, own_host.merge("type" => "network")), made(host, own_host.merge("name" => "opw_t_shop")), made(host, own_host, actions: %w[update]),
               made(port, own_port.merge("content" => %w[22 443])), made(address.sub(/"t\h+"/, '"t00000b"'), rule), made(address.sub("targets", "egress"), rule) ]).to all(satisfy { !inward.makes?(_1) })
    end

    it "lets the fleet agent's change be planned, with its rule in the other tenant" do
      propose(agent)
      expect(agent).to have_attributes(state: "waiting_for_approval", failure: nil)
      expect(agent.reach_rules.map { _1["tenant"] }).to eq(%w[shop fleet])
    end
  end

  # POSTGRES-LISTEN (PostgresUse): PostgreSQL's port, opened to the rail in front and exposed, or closed, before Ansible restarts it.
  describe "who uses PostgreSQL" do
    let(:payments) { railed_tenant!("payments", "protected", "private", interfaces: { "protected" => "opt11", "private" => "opt12" }) }
    let(:instance) { on_rail!(payments, "db-1", "private", family: "debian13") }
    let(:own) { "module.access_tenant_payments.opnsense_firewall" }
    let(:had) { { "app_user" => "pay", "app_databases" => [ "pay_production" ], "app_password" => { "secret" => "PAY_DB_PASSWORD" } } }
    let(:files) { Generated::TenantAccessFile }

    def installed!(postgres)
      ServiceSecret.put!(name: "PAY_DB_PASSWORD", value: "only-for-this-spec", actor: operator)
      InstanceService.create!(tenant: "payments", name: "db-1", state: "generated", services: { "docker" => {}, "postgres" => postgres }, commit_sha: "a" * 40, synced_at: 1.day.ago)
      FileUtils.mkdir_p(fake.join("files/tf-config/tenants/payments"))
      FileUtils.cp_r(Rails.root.join("../ansible/roles"), fake.join("files/ansible")) # the commit's catalog, for the summary
      answer("inventory.json", { "_meta" => { "hostvars" => { "db-1.example.net" => { "instance_tenant" => "payments", "instance_name" => "db-1" } } } }.to_json)
      answer("recap", "db-1.example.net : ok=9 changed=4 unreachable=0 failed=0 skipped=0")
      fake.join("files/tf-config/tenants/payments/instance_db-1.services.yml").write(Generated::ServicesFile.new(tenant: "payments", name: "db-1", services: { "docker" => {}, "postgres" => postgres }, catalog:).content)
    end

    def port_plan(change, *other, action: "create", from: "protected", to: files.host_alias("db-1"))
      rail = TenantRail.by_key("payments/#{from}")
      things = { %(filter.openings["#{change.reach_rules.sole['id']}"]) => firewall_rule(source: rail.alias_name, on: rail.interface_identifier, to:, port: files.port_alias("db-1", "postgres")),
                 'alias.hosts["db-1"]' => firewall_alias(files.host_alias("db-1"), "db-1.example.net"), 'alias.ports["db-1/postgres"]' => firewall_alias(files.port_alias("db-1", "postgres"), %w[5432], type: "port") }
      made = things.map { |at, values| planned("#{own}_#{at}", [ action ], **(action == "create" ? { after: values, unknown: { "id" => true } } : { before: values })) }
      network_plan(rules_plan(change, *made, *other, only: []))
    end

    def written!(change)
      change.file_operations.each { |operation, file| operation == :delete ? FileUtils.rm_f(fake.join("files", file)) : (FileUtils.mkdir_p(fake.join("files", File.dirname(file.path))) && fake.join("files", file.path).write(file.content)) }
    end

    def apply(change)
      stub_ci(ci_passed, branch: change.branch)
      written!(change)
      answer("head", change.head_sha)
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
      perform("service_apply", Runs::ServiceApplyJob).tap { change.reload }
    end

    def facts(change) = change.plan_summary["rows"].map { [ _1["label"], _1["value"], _1["was"], _1["note"] ] }

    it "opens the port first and exposes it, then restarts PostgreSQL, under one approval that says all of it", :records_steps do
      installed!(had)
      change = PostgresUse.new(instance:, to: "other_instances").submit!(actor: operator)
      port_plan(change)
      expect(propose(change).failure_said).to be_nil
      expect(change.state).to eq("waiting_for_approval")
      expect(facts(change)).to eq([ [ "PostgreSQL", "Apps on other instances can use it", nil, "With its user and password, on 5432" ], [ "Can reach it", "payments' protected rail", nil, "Every instance on it" ],
                                    [ "Also", "db-1's own rail", nil, "Instances beside it need no rule" ], [ "Restarts", "PostgreSQL on db-1", nil, "Its apps lose their connection for some seconds" ] ])
      expect(a_request(:post, %r{/pulls\z}).with { JSON.parse(_1.body)["body"].include?("Also opens port 5432 of `db-1` to `payments/protected` (POSTGRES-LISTEN)") }).to have_been_made
      run = apply(change)
      expect([ run.failure_said, change.state ]).to eq([ nil, "applied" ])
      expect(done).to eq([ "tf-config/projects/network", "play" ])
      expect(lines(run)).to include("Applied tf-config/projects/network: 1 rule added.", "postgres is exposed on db-1.")
      expect(instance.port_exposures.sole).to have_attributes(name: "postgres", ports: [ "5432" ], protocol: "TCP")
      expect(ChangeSteps.new(change).to_a.map(&:label)).to eq([ "Final checks", "Open its port", "Update db-1's services" ])
    end

    it "closes it first, with the file that had only that, and exposes it no more" do
      installed!(had.merge("used_by" => "other_instances"))
      instance.port_exposures.create!(name: "postgres", ports: [ "5432" ], protocol: "TCP")
      rules_on_main!(payments, vms: { "db-1" => { "host" => "db-1.example.net", "rail" => "payments/private", "ports" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } },
                               openings: [ { "id" => "o00000a", "from" => "payments/protected", "vm" => "db-1", "port" => "postgres" } ])
      fake.join("files/tf-config/projects/network/access_tenant_payments.tf").write(ChangeRequest.last.file_operations.sole.last.content)
      change = PostgresUse.new(instance:, to: "").submit!(actor: operator)
      port_plan(change, action: "delete")
      expect(propose(change).failure_said).to be_nil
      expect(facts(change)).to eq([ [ "PostgreSQL", "Only apps on db-1 can use it", nil, nil ], [ "Can reach it", "Deleted", "payments' protected rail", nil ], [ "Exposed port", "Deleted", "postgres, 5432", nil ], [ "Restarts", "PostgreSQL on db-1", nil, "Its apps lose their connection for some seconds" ] ])
      answer("recap", "db-1.example.net : ok=9 changed=1 unreachable=0 failed=1 skipped=0")
      run = apply(change)
      expect(change.state).to eq("failed")
      expect(lines(run)).to include("Applied tf-config/projects/network: 1 rule removed.", "postgres is no longer exposed on db-1.")
      expect([ instance.port_exposures.count, ChangeRequest.tenant_access_state("payments"), change.reach_opened? ]).to eq([ 0, nil, true ])
      expect(ApplicationController.helpers.reach_stays(change)).to eq("Payments' protected rail can't reach db-1 on 5432 any more. That stays.")
    end

    it "is refused when the plan opens anything else, or to anyone else" do
      installed!(had)
      other = planned("#{own}_filter.openings[\"o999999\"]", %w[create], after: {})
      { ->(change) { port_plan(change, other) } => "the plan would also create", ->(change) { port_plan(change, from: "private") } => "the plan would also create", ->(change) { port_plan(change, to: "any") } => "the plan would also create",
        ->(change) { port_plan(change, action: "delete") } => "the plan would also delete", ->(change) { network_plan(rules_plan(change, only: [])) } => "the plan doesn't add the rule to db-1" }.each do |plan, why|
        change = PostgresUse.new(instance: instance.reload, to: "other_instances").submit!(actor: operator)
        plan.(change)
        propose(change)
        expect(change).to have_attributes(state: "failed", failure: include(why))
        change.update_columns(state: "rejected")
      end
      expect(instance.port_exposures).to be_empty
    end

    it "merges nothing once the rails in front aren't those that its approval names" do
      installed!(had)
      change = PostgresUse.new(instance:, to: "other_instances").submit!(actor: operator)
      port_plan(change)
      propose(change)
      allow(PostgresUse).to receive(:stale).and_return("the rails of payments changed since this was planned")
      apply(change)
      expect(change).to have_attributes(merge_sha: nil, failure: include("the rails of payments changed since this was planned: nothing was merged"))
      expect([ done, instance.port_exposures.count ]).to eq([ [], 0 ])
    end

    it "asks again after the merge, however long ago that is, and opens or closes nothing once it isn't so" do
      installed!(had)
      change = PostgresUse.new(instance:, to: "other_instances").submit!(actor: operator)
      port_plan(change)
      propose(change)
      allow(PostgresUse).to receive(:stale).and_return(nil, "the rails of payments changed since this was planned")
      apply(change)
      expect(change).to have_attributes(merge_sha: "c" * 40, state: "failed", failure: "the rails of payments changed since this was planned: nothing was changed. On its PostgreSQL tab, change who uses it to apps on db-1")
      expect([ done, instance.port_exposures.count, change.reach_opened? ]).to eq([ [], 0, false ])
    end

    it "ends once main no longer has it, whichever way it was changed back, and holds nothing" do
      installed!(had)
      change = PostgresUse.new(instance:, to: "other_instances").submit!(actor: operator)
      port_plan(change)
      propose(change)
      allow(PostgresUse).to receive(:stale).and_return(nil, "the rails of payments changed since this was planned")
      apply(change)
      allow(PostgresUse).to receive(:stale).and_call_original
      main = fake.join("files/tf-config/tenants/payments/instance_db-1.services.yml")
      open = main.read
      main.write(Generated::ServicesFile.new(tenant: "payments", name: "db-1", services: { "docker" => {}, "postgres" => had }, catalog:).content)
      expect(change.plan_again!(actor: operator)).to be(true)
      propose(change)
      expect(change).to have_attributes(state: "superseded", superseded_by: nil, failure: "Main no longer has it, so it ended. Nothing more was done.")
      expect([ done, instance.port_exposures.count, ServicesRequest.new(instance:).pending_change ]).to eq([ [], 0, nil ])
      expect(Run.where(job_type: "plan", root: "payments").count).to eq(1) # for its pages
      expect(ChangeRequest.tenant_access_state("payments")["openings"]).to be_present # main's rules file wasn't changed back

      back = change.dup.tap { |own| own.update!(reach: { "use" => "own", "rules" => [] }, files: [ change.files.first ], state: "proposing", superseded_by: nil, plan_run: nil, apply_run: nil) }
      main.write(open)
      Runs.start!(job_type: "service_propose", parameters: { tenant: "payments", change_request: back.id }, actor: operator)
      propose(back)
      expect(back.state).to eq("superseded")
    end

    it "says what stays when its rule was applied, and that rule goes once the port is exposed no longer, though main's file hasn't it", :records_steps do
      installed!(had)
      change = PostgresUse.new(instance:, to: "other_instances").submit!(actor: operator)
      port_plan(change)
      propose(change)
      answer("recap", "db-1.example.net : ok=9 changed=1 unreachable=0 failed=1 skipped=0")
      apply(change)
      expect([ change.state, change.reach_opened?, instance.port_exposures.count ]).to eq([ "failed", true, 1 ])
      instance.port_exposures.delete_all # the worker stopped in between
      fake.join("files/tf-config/tenants/payments/instance_db-1.services.yml").write(Generated::ServicesFile.new(tenant: "payments", name: "db-1", services: { "docker" => {}, "postgres" => had }, catalog:).content)
      rules = fake.join("files/tf-config/projects/network/access_tenant_payments.tf")
      FileUtils.rm(rules)
      change.plan_again!(actor: operator)
      propose(change)
      expect(change).to have_attributes(state: "superseded", failure: "Main no longer has it, so it ended. Payments' protected rail can still reach db-1 on 5432: stop exposing it on its Overview.")

      # Chosen again, no rule would be made, and nothing would say so.
      again = PostgresUse.new(instance: instance.reload, to: "other_instances")
      expect([ again.valid?, again.errors.full_messages ]).to eq([ false, [ "Payments' protected rail can still reach db-1 on 5432. Stop exposing it first." ] ])
      refused = ExposeRequest.new(instance:, operation: "remove", params: { name: "postgres" }).submit!(actor: operator)
      answer("plan.json", rules_plan(change, planned("#{own}_filter.openings[\"o999999\"]", %w[create], after: {}), only: []).to_json)
      perform("propose", Runs::ProposeJob)
      expect(refused.reload).to have_attributes(state: "failed", merged?: false, failure: include("the plan would"))
      expect(ChangeRequest.pending_tenant_access("payments")).to be_nil

      close = ExposeRequest.new(instance: instance.reload, operation: "remove", params: { name: "postgres" }).submit!(actor: operator)
      expect(close.exposure["opens"]).to eq([ { "id" => change.reach_rules.sole["id"], "from" => "payments/protected" } ])
      port_plan(change, action: "delete")
      answer("plan.json", fake.join("network.json").read)
      WebMock.reset_executed_requests!
      perform("propose", Runs::ProposeJob)
      expect(close.reload).to have_attributes(state: "waiting_for_approval", pr_number: nil, merged?: true, closed_on_main?: true, merged_reject_refusal: "It has started, so it can't be rejected.")
      expect(a_request(:post, %r{/pulls\z})).not_to have_been_made
      expect(close.plan_summary["also"].map { _1.values_at("action", "address") }).to eq([ [ "deleted", %(#{own}_filter.openings["#{change.reach_rules.sole['id']}"]) ] ]) # a real plan has the networks' names, for its rows
      expect(PostgresUse.new(instance: instance.reload, to: "other_instances").refusal).to include("Change ##{close.id}")
      expect(close.closing).to include("pairs", "lasts") # what is connected through it, for the approval to say
      expect(close.approve!(actor: operator, plan_hash: close.plan_hash)).to be(true)
      done_before = done.size
      perform("apply", Runs::ApplyJob)
      expect([ close.reload.failure, close.state, done.drop(done_before), instance.port_exposures.count, ChangeRequest.tenant_access_state("payments") ]).to eq([ nil, "applied", [ "tf-config/projects/network" ], 0, nil ])
      expect(PostgresUse.new(instance: instance.reload, to: "other_instances")).to be_valid
      instance.port_exposures.create!(name: "postgres", ports: [ "5432" ], protocol: "TCP") # exposed since, by hand: used as it is
      expect(PostgresUse.new(instance: instance.reload, to: "other_instances")).to be_valid
    end

    it "is taken back when main's rules file was changed back already, committing nothing of it" do
      installed!(had.merge("used_by" => "other_instances"))
      instance.port_exposures.create!(name: "postgres", ports: [ "5432" ], protocol: "TCP")
      rules_on_main!(payments, vms: { "db-1" => { "host" => "db-1.example.net", "rail" => "payments/private", "ports" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } },
                               openings: [ { "id" => "o00000a", "from" => "payments/protected", "vm" => "db-1", "port" => "postgres" } ])
      change = PostgresUse.new(instance:, to: "").submit!(actor: operator)
      port_plan(change, action: "delete")
      run = propose(change)
      expect([ change.failure, change.state ]).to eq([ nil, "waiting_for_approval" ])
      expect(lines(run).grep(/git add/).sole).not_to include("access_tenant_payments.tf")
    end

    it "is forgotten with its rule when neither was applied and main has neither, so the next one opens it again" do
      installed!(had)
      change = PostgresUse.new(instance:, to: "other_instances").submit!(actor: operator)
      port_plan(change)
      propose(change)
      change.update_columns(state: "failed", merge_sha: "c" * 40, merged_at: Time.current)
      change.plan_again!(actor: operator)
      propose(change)
      expect(change.failure).to eq("Main no longer has it, so it ended. Nothing more was done.")
      expect([ ChangeRequest.tenant_access_state("payments"), ChangeRequest.tenant_access_states_on_main ]).to eq([ nil, {} ])
      expect(PostgresUse.new(instance: instance.reload, to: "other_instances").submit!(actor: operator).reach_rules.size).to eq(1)
    end

    it "forgets a taking back that main dropped before its rule went, which is there as it was" do
      installed!(had.merge("used_by" => "other_instances"))
      instance.port_exposures.create!(name: "postgres", ports: [ "5432" ], protocol: "TCP")
      rules_on_main!(payments, vms: { "db-1" => { "host" => "db-1.example.net", "rail" => "payments/private", "ports" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } },
                               openings: [ { "id" => "o00000a", "from" => "payments/protected", "vm" => "db-1", "port" => "postgres" } ])
      fake.join("files/tf-config/projects/network/access_tenant_payments.tf").write(ChangeRequest.last.file_operations.sole.last.content)
      change = PostgresUse.new(instance:, to: "").submit!(actor: operator)
      change.update_columns(state: "failed", merge_sha: "c" * 40, merged_at: Time.current)
      expect(ChangeRequest.tenant_access_state("payments")).to be_nil
      change.plan_again!(actor: operator)
      propose(change)
      expect(change.failure).to eq("Main no longer has it, so it ended. Nothing more was done.")
      expect(ChangeRequest.tenant_access_state("payments")["openings"].sole["id"]).to eq("o00000a")
    end

    it "says where to close a port that was exposed after its taking back was merged" do
      installed!(had.merge("used_by" => "other_instances"))
      change = PostgresUse.new(instance:, to: "").submit!(actor: operator)
      propose(change)
      change.update_columns(merge_sha: "c" * 40, merged_at: Time.current)
      instance.port_exposures.create!(name: "postgres", ports: [ "5432" ], protocol: "TCP")
      apply(change)
      expect(change.failure).to eq("its port was exposed since this was planned: nothing was changed. Stop exposing it on db-1's Overview, then try again")
      expect(ExposeRequest.new(instance: instance.reload, operation: "remove", params: { name: "postgres" })).to be_valid
    end

    it "applies nothing when main was changed back after its approval" do
      installed!(had)
      change = PostgresUse.new(instance:, to: "other_instances").submit!(actor: operator)
      port_plan(change)
      propose(change)
      change.update_columns(merge_sha: "c" * 40, merged_at: Time.current)
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
      fake.join("files/tf-config/tenants/payments/instance_db-1.services.yml").write(Generated::ServicesFile.new(tenant: "payments", name: "db-1", services: { "docker" => {}, "postgres" => had }, catalog:).content)
      perform("service_apply", Runs::ServiceApplyJob)
      expect([ change.reload.state, done, instance.port_exposures.count ]).to eq([ "superseded", [], 0 ])
    end

    it "is open again when its taking back can't be planned" do
      installed!(had)
      change = PostgresUse.new(instance:, to: "other_instances").submit!(actor: operator)
      change.update_columns(state: "failed", failure: "It stopped", merge_sha: "c" * 40, merged_at: Time.current, approved_at: Time.current)
      back = PostgresUse.new(instance: instance.reload, to: "").submit!(actor: operator)
      stub_request(:post, %r{/pulls\z}).to_return(status: 500)
      propose(back)
      expect([ back.state, back.merged?, change.reload.state, change.superseded_by ]).to eq([ "failed", false, "failed", nil ])

      # tried again, once its pull request was closed on GitHub
      back.update_columns(pr_number: 42, replan_head_sha: "c" * 40)
      expect(back.plan_again!(actor: operator)).to be(true)
      expect(change.reload.state).to eq("superseded")
      stub_request(:get, %r{/pulls/42\z}).to_return(status: 200, body: { number: 42, state: "closed", merged: false, base: { ref: "main" }, head: { ref: back.branch, repo: { full_name: "hostilecity/op-works" } } }.to_json)
      propose(back)
      expect([ back.failure, change.reload.state, change.superseded_by ]).to match([ include("was closed on GitHub"), "failed", nil ])
    end

    it "exposes the port alone where no rail is in front, asking nothing of OPNsense" do
      instance.update!(rail: "protected")
      installed!(had)
      change = PostgresUse.new(instance: instance.reload, to: "other_instances").submit!(actor: operator)
      propose(change)
      expect(facts(change).second).to eq([ "Can reach it", "db-1's own rail", nil, "Instances beside it need no rule" ])
      apply(change)
      expect([ change.state, done, instance.port_exposures.count ]).to eq([ "applied", [ "play" ], 1 ])
    end
  end
end
