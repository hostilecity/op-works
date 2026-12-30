require "rails_helper"

# An app put online (ONLINE-ONE-CHANGE): its rules, its sign-in, its tunnel and its hostname under one approval and in that order, so
# that the hostname never answers before its sign-in; what is left when a part stops; and what asks again. Against stand-ins for git,
# terraform and Ansible, each root's plan being what the change's files make.
RSpec.describe "Changes that put an app online" do
  include_context "terraform stand-ins"
  include ReachPlans

  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:access) { "https://api.cloudflare.com/client/v4/accounts/#{OnlineHelpers::ACCOUNT}/access" }
  let!(:web) do
    new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt8")
    app!("payments", "web-1")
  end
  let!(:edge) do
    new_tenant!("edge", posture: "public", root_written: true, interface_identifier: "opt9")
    app!("edge", "edge-1")
  end

  def json(body, status: 200) = { status:, body: body.to_json, headers: { "Content-Type" => "application/json" } }

  def put_online(app = web, **params) = OnlineRequest.new(instance: app, params: { hostname: "shop", **params }).tap { |form| form.valid? || raise(form.errors.full_messages.to_sentence) }.submit!(actor: operator)

  # What Terraform makes of the sign-in's file: each hostname's application, and its list's policy.
  def sign_in_changes(change)
    change.files.filter_map { _1["access_control"] }.flat_map { |file| file["hostnames"].map { [ "module.access_control_#{file['name']}", _1 ] } }.flat_map do |own, host|
      [ planned(%(#{own}.cloudflare_zero_trust_access_policy.allow["#{host['allow']}"]), "create", after: { "name" => "op-works: #{host['allow']}", "decision" => "allow", "account_id" => "acc" }, unknown: { "id" => true }),
        planned(%(#{own}.cloudflare_zero_trust_access_application.host["#{host['hostname']}"]), "create", unknown: { "id" => true, "policies" => [ true ] },
                after: { "name" => host["hostname"], "domain" => host["hostname"], "type" => "self_hosted", "session_duration" => host["session"], "policies" => [ nil ], "auto_redirect_to_identity" => true, "allowed_idps" => [ "otp" ], "account_id" => "acc" }) ]
    end
  end

  def tunnel_changes(change)
    own, values = "module.tunnel_#{change.instance_name}", change.tunnel_values
    made = values["install"] ? [ planned("#{own}.random_bytes.secret", "create", after: { "length" => 32 }), planned("#{own}.cloudflare_zero_trust_tunnel_cloudflared.this", "create", after: { "name" => values["tunnel_name"], "account_id" => "acc", "config_src" => "local" }, unknown: { "id" => true }) ] : []
    host = change.online&.fetch("hostname") || values["routes"].last
    target = { after: record(host, content: values["install"] ? nil : "t-1.cfargotunnel.com", type: "CNAME", proxied: true, ttl: 1), unknown: values["install"] ? { "content" => true } : {} }
    return [ *made, planned(Generated::TunnelFile.record_address(host), "update", before: record(host, content: nil, type: "CNAME", proxied: true), importing: { "id" => "x" }, **target) ] if change.takes_over.any?

    [ *made, planned(%(#{own}.cloudflare_record.route["#{host}"]), "create", **target) ]
  end

  # The plans that each root would give now. same: the tunnel is in the app's root, whose plan has the sign-in too until it is applied.
  def plans!(change, other: [])
    ansible_has_all!
    signs, tunnel = sign_in_changes(change), tunnel_changes(change) + other
    same = change.online["tenant"] == change.root
    file = ->(name, *changes, **extra) { answer("#{name}.json", plan_of(*changes, **extra).instance_variable_get(:@plan).to_json) }
    file.("sign_in", *signs, complete: false)
    file.("sign_in.after", held: signs.to_h { [ _1["address"], _1["change"]["after"] ] })
    there = change.tunnel_values["install"] ? {} : { "module.tunnel_#{change.instance_name}.cloudflare_zero_trust_tunnel_cloudflared.this" => { "id" => "t-1" } }
    file.(change.root, *(signs if same), *tunnel, held: there)
    file.("#{change.root}.after", *tunnel, held: there)
    answer("network.json", rules_plan(change).to_json) if change.reach_rules.any?
  end

  def main_has(change)
    change.file_operations.each { |_, file| FileUtils.mkdir_p(fake.join("files", File.dirname(file.path))) && fake.join("files", file.path).write(file.content) }
  end

  # Every instance there is, as Ansible finds it, and Ansible's roles.
  def ansible_has_all!
    hosts = Instance.current.to_h { [ _1.dns_name, { "instance_tenant" => _1.tenant, "instance_name" => _1.name } ] }
    answer("inventory.json", { "_meta" => { "hostvars" => hosts } }.to_json)
    answer("hosts", hosts.keys.join(" "))
    FileUtils.cp_r(Rails.root.join("../ansible/roles"), fake.join("files/ansible")) unless fake.join("files/ansible/roles").exist?
  end

  def perform(type, job) = Run.where(job_type: type).order(:id).last.tap { job.perform_now(_1.id) }.reload

  def propose(change)
    plans!(change)
    perform("service_propose", Runs::ServiceProposeJob).tap { change.reload }
  end

  def approve(change)
    main_has(change)
    answer("head", change.head_sha)
    stub_ci(ci_passed, branch: change.branch)
    expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
  end

  def apply(change)
    approve(change)
    perform("service_apply", Runs::ServiceApplyJob).tap { change.reload }
  end

  # What was done, in order: each root's apply (the sign-in's by itself), and each play.
  def done
    calls.filter_map do |call|
      if call["tool"] == "terraform" && call["args"].first == "apply" then call["dir"].include?("/roots/sign_in/") ? "sign-in" : File.basename(call["dir"])
      elsif call["tool"] == "ansible-playbook" && call["args"].exclude?("--check") then call["args"].any? { _1.include?("tunnel_ready") } ? "tunnel ready" : "play"
      end
    end
  end

  def again(change)
    expect(change.plan_again!(actor: operator)).to be(true)
    perform("service_propose", Runs::ServiceProposeJob)
    change.reload
  end

  before do
    StoredCatalog.record!(catalog:, commit_sha: main_sha)
    cloudflare_for_apps!("example.net")
    allow_list!
    %w[Cloudflare Debian].each { OpnsenseAlias.create!(name: _1, alias_type: "host", seen_at: Time.current) }
    stub_request(:get, %r{\Ahttps://opnsense\.lan/api/firewall/alias/search_item}).to_return(json({ rows: %w[Cloudflare Debian].map { { name: _1, type: "host", content: "x" } } }))
    Integration.transaction { Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator) }
    stub_request(:get, "#{access}/apps?per_page=50&page=1").to_return(json({ result: [], result_info: { total_pages: 1 } }))
    stub_request(:get, "#{access}/identity_providers?per_page=50&page=1").to_return(json({ result: [ { id: "otp", type: "onetimepin" } ], result_info: { total_pages: 1 } }))
    stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(json({ number: 42, html_url: "https://github.com/hostilecity/op-works/pull/42" }, status: 201))
    stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/42/merge").to_return(json({ merged: true, sha: "c" * 40 }))

    FileUtils.mkdir_p([ "ansible", "tf-config/projects/network" ].map { fake.join("files", _1) })
    fake.join("files/tf-config/shared.tfvars").write(%(cloudflare_account_id = "#{OnlineHelpers::ACCOUNT}"\n))
    %w[payments edge].each do |tenant|
      root = fake.join("files/tf-config/tenants", tenant).tap { FileUtils.mkdir_p(_1) }
      root.join("variables.tf").write(Generated::TenantRoot::File.new(tenant:, file: "variables.tf", bucket: "tf-state-example").content)
      root.join(".terraform.lock.hcl").write("#{Runs::TunnelWork::RANDOM} {\n}\n")
    end
    answer("credential", { AccountTag: OnlineHelpers::ACCOUNT, TunnelID: "t", TunnelSecret: "c2VjcmV0" * 4 }.to_json)
    answer("recap", "ok=9 changed=1 unreachable=0 failed=0 skipped=0")
    record = %(ruby --disable-gems -rjson -e 'File.open(ENV["FAKE_CALLS"], "a") { |f| f.puts({ tool: ARGV[0], args: ARGV[1..], dir: Dir.pwd, env: ENV.to_h }.to_json) }' -- "$(basename "$0")" "$@")
    { "ansible-inventory" => %(cat "#{fake}/inventory.json"), "ansible-playbook" => %([ "$1" = tunnel_origins.yml ] && echo '    "msg": "OP_WORKS_ORIGINS {\\"problems\\": []}"'; echo "PLAY RECAP ****"; for h in $(cat "#{fake}/hosts"); do case "$*" in (*$h*) echo "$h : $(cat "#{fake}/recap")" ;; esac; done; echo),
      # Once the sign-in is applied, its plan has nothing left to do, and neither has its root's.
      "terraform" => <<~SH }.each do |tool, body|
        [ "$1" != plan ] || case "$*" in *-target=module.access_control_*) touch .part ;; *) rm -f .part ;; esac
        here=$(basename "$PWD"); [ ! -f .part ] || here=sign_in
        plan="#{fake}/$here.json"; [ -f "#{fake}/signed_in" ] && [ -f "#{fake}/$here.after.json" ] && plan="#{fake}/$here.after.json"
        case "$1" in
          init) echo "Terraform has been successfully initialized!" ;;
          plan) echo "Plan of $here."; exit 2 ;;
          show) cat "$plan" ;;
          output) cat "#{fake}/credential" ;;
          apply) [ -f "#{fake}/$here.fails" ] && exit 1; [ $here = sign_in ] && touch "#{fake}/signed_in"; echo "Apply complete!" ;;
        esac
      SH
      fake.join(tool).write("#!/bin/sh\nFAKE_CALLS=#{fake}/calls; export FAKE_CALLS\n#{record}\n#{body}\n")
      fake.join(tool).chmod(0o755)
    end
    ansible_has_all!
    [ Runs::ServiceProposeJob, Runs::ServiceApplyJob ].each do |job|
      { WORKSPACES: "", PLUGIN_CACHE: "plugins", PROVIDER_PACKAGES: "packages", KNOWN_HOSTS: "known_hosts" }.each { |name, dir| stub_const("#{job}::#{name}", -> { dir.empty? ? workspaces : workspaces.join(dir) }) }
    end
  end

  def expect_applied(change, order)
    run = propose(change)
    expect([ run.failure_said, change.state ]).to eq([ nil, "waiting_for_approval" ])
    expect(done).to be_empty
    run = apply(change)
    expect([ run.failure_said, change.state ]).to eq([ nil, "applied" ])
    expect(done).to eq(order)
  end

  describe "the order" do
    it "is the rules, the sign-in, then the tunnel and the hostname, through another tenant's tunnel", :records_steps do
      tunnel_on!(edge, name: "edge")
      change = put_online
      expect_applied(change, %w[network sign-in edge play])
      expect(change).to have_attributes(reach_opened?: true, signed_in?: true)
      expect(web.port_exposures.sole.name).to eq("https")
      expect(ChangeSteps.new(change).to_a.map(&:label)).to eq([ "Final checks", "Allow what it must reach", "Set up its sign-in", "Update the tunnel in Cloudflare", "Update edge-1's services" ])
      targets = tool_calls("terraform", "plan").select { _1["dir"].include?("/roots/sign_in/") }.map { |call| call["args"].grep(/\A-target/) }
      expect(targets.uniq).to eq([ [ "-target=module.access_control_web-1" ] ])
      expect(tool_calls("git", "add").first["args"].drop(2)).to eq(change.recorded_paths)
      expect(a_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").with { JSON.parse(_1.body)["body"].include?("Puts `web-1` in tenant `payments` online at `shop.example.net` (ONLINE-ONE-CHANGE), with its sign-in applied before the hostname") }).to have_been_made
      expect(Run.where(job_type: "plan").pluck(:root)).to match_array(%w[payments edge])
    end

    it "is the same in one root, whose plan is made again once the sign-in is there" do
      tunnel_on!(web, name: "payments")
      change = put_online
      expect(change.roots).to eq([ "payments" ])
      expect_applied(change, %w[sign-in payments play])
      after = calls.index { _1["tool"] == "terraform" && _1["args"].first == "apply" }
      expect(calls.drop(after + 1).count { _1["tool"] == "terraform" && _1["args"].first == "plan" }).to eq(1)
    end

    it "is the same with a new tunnel" do
      change = put_online
      expect_applied(change, %w[network sign-in payments play])
      expect(change.tunnel_values["install"]).to be(true)
    end

    it "has no part of a sign-in without one" do
      change = put_online(sign_in: "none")
      expect_applied(change, %w[network payments play])
      expect([ change.signed_in?, AccessControl.new(web).installed? ]).to eq([ false, false ])
    end

    it "takes a hostname over from another tunnel only after its sign-in, once this one serves it" do
      tunnel_on!(edge, name: "edge")
      TunnelRead.create!(tenant: "edge", name: "edge-1", state: "online", vm: { "tunnel_id" => "6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10" }, read_at: Time.current)
      was = { id: "d" * 32, type: "CNAME", name: "shop.example.net", proxied: true, content: "11111111-2222-4333-8444-555555555555.cfargotunnel.com" }
      stub_request(:get, %r{\Ahttps://api\.cloudflare\.com/client/v4/zones/\h{32}/dns_records\?name=shop}).to_return(json({ result: [ was ] }))
      change = put_online
      answer("edge.json", "{}")
      allow_any_instance_of(Runs::ServiceProposeJob).to receive(:lock_providers!).and_wrap_original { |original, *args| plans!(change.reload).then { original.call(*args) } } # rubocop:disable RSpec/AnyInstance -- its records are known by then
      allow_any_instance_of(Runs::ServiceApplyJob).to receive(:refuse_leftovers!) # rubocop:disable RSpec/AnyInstance -- main's plan, which has none
      perform("service_propose", Runs::ServiceProposeJob)
      change.reload
      expect([ change.failure, change.takes_over.keys ]).to eq([ nil, [ "shop.example.net" ] ])
      expect(change.plan_facts["rows"].map { _1.values_at("label", "value") }).to eq([ [ "Goes online", "shop.example.net" ], [ "Sign-in", "By email, owner-only" ], [ "Tunnel", "edge, on edge-1" ], [ "shop.example.net's DNS record", "Points to this tunnel" ] ])
      expect(change.plan_facts["effects"]).to include("level" => "note", "text" => "shop.example.net asks for the sign-in on its other tunnel too, until it has moved")
      expect(change.plan_facts["also"]).to be_empty
      answer("sign_in.fails", "")
      apply(change)
      expect(ChangePage.new(change).notice.now).to eq("shop.example.net is still on its other tunnel.")
      fake.join("sign_in.fails").delete
      answer("recap", "ok=3 changed=0 unreachable=0 failed=1 skipped=0")
      again(change)
      apply(change)
      expect(ChangePage.new(change).notice.now).to eq("shop.example.net is still on its other tunnel, now behind its sign-in.")
      answer("recap", "ok=9 changed=1 unreachable=0 failed=0 skipped=0")
      fake.join("calls").delete
      again(change)
      apply(change)
      expect([ change.failure, done ]).to eq([ nil, [ "play", "tunnel ready", "edge" ] ])
    end
  end

  it "says it all once on its page, for the approval" do
    tunnel_on!(edge, name: "edge")
    change = put_online
    propose(change)
    expect(change.plan_facts["rows"].map { _1.values_at("label", "value", "note") }).to eq([ [ "Goes online", "shop.example.net", "To web-1, 443" ], [ "Sign-in", "By email, owner-only", "1 address, asked again after 24 hours" ], [ "Tunnel", "edge, on edge-1", nil ] ])
    expect(change.plan_facts.values_at("also", "effects")).to all(be_empty)
    expect(ChangePage.new(change)).to have_attributes(headline: "Put shop.example.net online", tenant: "payments", tenants: contain_exactly("payments", "edge"))

    change.update_columns(state: "rejected")
    change = put_online(app!("payments", "jobs-1"), hostname: "jobs", tunnel: "new/jobs-1", sign_in: "none", scheme: "http", port: "80")
    propose(change)
    expect(change.plan_facts["rows"].map { _1.values_at("label", "value", "note") }).to eq([ [ "Goes online", "jobs.example.net", "To jobs-1, 80 over HTTP" ], [ "Sign-in", "None", nil ], [ "Tunnel", "A new one, on jobs-1", "Named payments in Cloudflare" ] ])
    expect(change.plan_facts["effects"]).to eq([ { "level" => "warn", "text" => "Anyone on the internet can open it." } ])
    expect(change.plan_facts["also"]).to be_empty
  end

  it "says in one root what each does, and lists what the page has no words for" do
    tunnel_on!(web, name: "payments", routes: [ { "hostname" => "a.example.net", "vm" => "web-1", "port" => 80, "scheme" => "http" } ])
    change = put_online
    plans!(change)
    text = fake.join("payments.json").read
    json = JSON.parse(text)
    app = json["resource_changes"].find { _1["type"] == "cloudflare_zero_trust_access_application" }
    app["change"]["after"]["name"] = "another"
    answer("payments.json", json.to_json)
    perform("service_propose", Runs::ServiceProposeJob)
    expect(change.reload.plan_facts["rows"].map { _1["label"] }).to eq([ "Goes online", "Sign-in", "Tunnel" ])
    expect(change.plan_facts["also"].sole).to include("own" => true, "changes" => [ include("name" => "name", "value" => "another") ])
  end

  describe "a part that stops" do
    def stopped(change) = ChangePage.new(change).then { [ _1.headline, _1.notice.now, ApplicationController.helpers.reach_stays(change) ] }

    before do
      tunnel_on!(edge, name: "edge")
      @change = put_online
      propose(@change)
    end

    let(:change) { @change }

    it "leaves the rules out of the next try once they are there, and does the rest" do
      answer("sign_in.fails", "")
      apply(change)
      expect(done).to eq(%w[network sign-in])
      expect(stopped(change)).to eq([ "Put shop.example.net online didn't finish", "shop.example.net isn't online yet.", "payments takes traffic from edge now. That stays." ])
      fake.join("sign_in.fails").delete
      again(change)
      expect(change).to have_attributes(state: "waiting_for_approval", planned_roots: %w[payments edge])
      expect(done.size).to eq(2) # nothing before it is approved again
      apply(change)
      expect([ change.state, done.drop(2) ]).to eq([ "applied", %w[sign-in edge play] ])
    end

    it "keeps the sign-in when the tunnel's part fails, and doesn't apply it again" do
      answer("edge.fails", "")
      apply(change)
      expect(done).to eq(%w[network sign-in edge])
      expect(stopped(change)).to eq([ "Put shop.example.net online didn't finish", "shop.example.net isn't online yet.", "Its sign-in is in place, and payments takes traffic from edge now. That stays." ])
      fake.join("edge.fails").delete
      again(change)
      apply(change)
      expect([ change.state, done.drop(3) ]).to eq([ "applied", %w[edge play] ])
    end

    it "stops at the instance the same way" do
      answer("recap", "ok=3 changed=0 unreachable=0 failed=1 skipped=0")
      apply(change)
      expect([ change.state, done, stopped(change).second ]).to eq([ "failed", %w[network sign-in edge play], "shop.example.net isn't online yet." ])
    end

    it "is asked again when the sign-in's plan isn't the approved one, with nothing applied" do
      json = JSON.parse(fake.join("sign_in.json").read)
      json["resource_changes"].last["change"]["after"]["session_duration"] = "720h"
      answer("sign_in.json", json.to_json)
      expect(apply(change).failure_said).to start_with("main's services file, rules, sign-in, Terraform plan or Ansible roles aren't the ones approved")
      expect([ change.state, done ]).to eq([ "waiting_for_approval", [] ])
    end

    it "leaves nothing behind when it is rejected before the merge" do
      expect(change.reject!(actor: operator)).to be(true)
      expect([ web.port_exposures.count, AccessControl.new(web).pending_change, AccessControl.claims, TenantAccessRequest.held("payments").after ]).to eq([ 0, nil, {}, nil ])
    end
  end

  # The review of #743: main has the hostname and its sign-in, and the sign-in was never applied.
  describe "a sign-in that was never applied" do
    def stopped_before_it(tunnel_on)
      tunnel_on!(tunnel_on, name: "main")
      put_online.tap do |change|
        propose(change)
        answer("sign_in.fails", "")
        apply(change)
        again(change)
        expect(change).to have_attributes(state: "waiting_for_approval", merged?: true, sign_in_left?: true)
        # What main's services file says now, as a plan of it records it.
        InstanceService.find_by!(name: tunnel_on.name).update!(services: change.files.first["services"]["services"])
      end
    end

    def signed(hostname) = { "hostname" => hostname, "allow" => "owner-only", "session" => "24h", "bypass" => [] }

    def cloudflare_has(*domains) = stub_request(:get, "#{access}/apps?per_page=50&page=1").to_return(json({ result: domains.map { { domain: _1 } }, result_info: { total_pages: 1 } }))

    def failure_of(change, type = "propose", job = Runs::ProposeJob)
      perform(type, job)
      change.reload.failure
    end

    def put_back(tenant) = ChangeRequest.propose!(root: tenant, kind: "put_back", title: "Put #{tenant} back as it should be", files: [ { "put_back" => { "name" => nil } } ], actor: operator)

    def other_route(on)
      TunnelRoute.new(instance: on, operation: "add", params: { "hostname" => "other", "vm" => "web-1", "port" => "443" }).tap { |route| route.valid? || raise(route.errors.full_messages.to_sentence) }.submit!(actor: operator)
    end

    let(:unsigned) { "main has a sign-in for shop.example.net that isn't in place in Cloudflare, so it isn't brought online: " }

    %w[edge web].each do |on|
      it "can't be rejected, and can be finished, with the tunnel on #{on}" do
        change = stopped_before_it(public_send(on))
        expect(change.reject!(actor: operator)).to be(false)
        expect(PutBackRequest.unapplied(change.root)).to eq([ change ])
        fake.join("sign_in.fails").delete
        apply(change)
        expect(change).to have_attributes(state: "applied", sign_in_left?: false)
      end
    end

    it "is never passed by another change of the tunnel's root, though it was rejected" do
      stopped_before_it(edge).update_columns(state: "rejected") # as it could be, before
      expect(failure_of(put_back("edge"))).to eq("#{unsigned}put payments back as it should be first, then try again. Nothing was changed")
      ChangeRequest.last.update_columns(state: "rejected")
      expect(failure_of(other_route(edge), "service_propose", Runs::ServiceProposeJob)).to include(unsigned)
      expect(done).to eq(%w[network sign-in])
    end

    it "is never passed by one, though the console no longer knows of it, as after a restore" do
      stopped_before_it(edge).update_columns(state: "rejected", merge_sha: nil, merged_at: nil, online: nil, files: [ { "services" => { "name" => "edge-1", "services" => {} } } ])
      expect(failure_of(put_back("edge"))).to include(unsigned)
    end

    it "is never passed in one root either, where one plan would make both in no order" do
      change = stopped_before_it(web)
      change.update_columns(state: "rejected")
      expect(failure_of(put_back("payments"))).to eq("#{unsigned}save shop.example.net's policy again on web-1's Access Control tab first, which sets it up, then try again. Nothing was changed")
      cloudflare_has("shop.example.net") # as it is once somebody did
      ChangeRequest.last.update_columns(state: "rejected")
      expect(failure_of(put_back("payments"))).to be_nil
    end

    it "holds a play that would serve the hostname, with no plan of its own, before its approval and after" do
      stopped = stopped_before_it(edge)
      stopped.update_columns(state: "failed", target_path: "elsewhere") # so that another may have the file, which nothing lets it
      check = lambda do
        change = ChangeRequest.propose!(root: "edge", title: "Check and approve", kind: "services", actor: operator, files: [ { "services" => { "name" => "edge-1", "services" => stopped.files.first["services"]["services"], "main" => true } } ])
        [ change, failure_of(change, "service_propose", Runs::ServiceProposeJob) ]
      end
      expect(check.call.last).to eq("#{unsigned}finish change ##{stopped.id} first, then try again. Nothing was changed")

      cloudflare_has("shop.example.net")
      change, failure = check.call
      expect(failure).to be_nil
      cloudflare_has("elsewhere.example.net")
      expect(change.approve!(actor: operator, plan_hash: change.plan_hash)).to be(true)
      expect(failure_of(change, "service_apply", Runs::ServiceApplyJob)).to include(unsigned)
      expect(done).to eq(%w[network sign-in])
    end

    it "says so where Cloudflare can't be asked" do
      change = stopped_before_it(edge)
      job = Runs::ServiceInstallJob.new
      job.instance_variable_set(:@credentials, {})
      allow(Integration).to receive(:for).and_wrap_original { |original, *args| args == [ "cloudflare" ] ? instance_double(Integration, set_up?: false) : original.call(*args) }
      dir = Pathname(Dir.mktmpdir)
      FileUtils.mkdir_p(dir.join("repo/tf-config/tenants/payments"))
      change.file_operations.map(&:last).grep(Generated::AccessControlFile).each { dir.join("repo", _1.path).write(_1.content) }
      expect { job.send(:refuse_unsigned_routes!, dir, change.files.first["services"]["content"]) }.to raise_error(Runs::Failure, /\Amain has a sign-in for shop\.example\.net, and the console can't ask Cloudflare whether it is in place/)
      expect { job.send(:refuse_unsigned_routes!, dir, "") }.not_to raise_error
    end

    it "opens the Cloudflare token only for a hostname that main has a sign-in for" do
      job = Runs::ServiceInstallJob.new
      job.instance_variable_set(:@credentials, {})
      allow(Integration).to receive(:for).and_wrap_original { |original, *args| original.call(*args).tap { |found| allow(found).to receive(:credential).and_raise(CredentialBox::Unreadable) if args == [ "cloudflare" ] } }
      dir = Pathname(Dir.mktmpdir)
      FileUtils.mkdir_p(dir.join("repo/tf-config/tenants/payments"))
      tunnel = { ServiceCatalog::TUNNEL => { "routes" => [ { "hostname" => "shop.example.net" } ] } }.to_yaml
      expect { job.send(:refuse_unsigned_routes!, dir, tunnel) }.not_to raise_error
      file = Generated::AccessControlFile.new(tenant: "payments", name: "web-1", hostnames: [ signed("shop.example.net") ])
      dir.join("repo", file.path).write(file.content)
      expect { job.send(:refuse_unsigned_routes!, dir, tunnel) }.to raise_error(Runs::Failure, /can't be opened by this worker/)
    end

    # The review of #743, again: each planned while the other wasn't there, in one root.
    it "is finished by its own change, when Cloudflare refused it once and the hostname's route was merged meanwhile" do
      tunnel_on!(web, name: "main")
      protect = ChangeRequest.propose!(root: "payments", kind: "access_control", title: "Protect shop.example.net", actor: operator,
                                       files: [ { "access_control" => { "tenant" => "payments", "name" => "web-1", "hostnames" => [ signed("shop.example.net") ] } } ])
      signs = sign_in_changes(protect)
      answer("sign_in.json", plan_of(*signs, complete: false).instance_variable_get(:@plan).to_json)
      answer("payments.json", plan_of(*signs).instance_variable_get(:@plan).to_json)
      expect(failure_of(protect)).to be_nil
      route = TunnelRoute.new(instance: web, operation: "add", params: { "hostname" => "shop", "vm" => "web-1", "port" => "443" }).tap { |form| form.valid? || raise(form.errors.full_messages.to_sentence) }.submit!(actor: operator)
      record = tunnel_changes(route)
      held = { "module.tunnel_web-1.cloudflare_zero_trust_tunnel_cloudflared.this" => { "id" => "t-1" } }
      answer("payments.json", plan_of(*record, held:).instance_variable_get(:@plan).to_json)
      stub_request(:post, "https://api.github.com/repos/hostilecity/op-works/pulls").to_return(json({ number: 43, html_url: "https://github.com/hostilecity/op-works/pull/43" }, status: 201))
      stub_request(:put, "https://api.github.com/repos/hostilecity/op-works/pulls/43/merge").to_return(json({ merged: true, sha: "e" * 40 }))
      expect(failure_of(route, "service_propose", Runs::ServiceProposeJob)).to be_nil

      answer("sign_in.fails", "")
      approve(protect)
      expect(failure_of(protect, "apply", Runs::ApplyJob)).to be_present
      answer("payments.json", plan_of(*signs, *record, held:).instance_variable_get(:@plan).to_json)
      answer("payments.after.json", plan_of(*record, held:).instance_variable_get(:@plan).to_json)
      approve(route)
      expect(failure_of(route, "service_apply", Runs::ServiceApplyJob)).to eq("#{unsigned}finish change ##{protect.id} first, then try again. Nothing was changed")

      fake.join("sign_in.fails").delete
      expect(protect.plan_again!(actor: operator)).to be(true)
      expect(failure_of(protect)).to be_nil
      expect([ protect.state, protect.reject!(actor: operator) ]).to eq([ "waiting_for_approval", false ])
      approve(protect)
      expect([ failure_of(protect, "apply", Runs::ApplyJob), protect.state ]).to eq([ nil, "applied" ])
      expect(tool_calls("terraform", "plan").select { _1["args"].include?("-target=module.access_control_web-1") }.size).to eq(4)

      cloudflare_has("shop.example.net")
      again(route)
      approve(route)
      expect([ failure_of(route, "service_apply", Runs::ServiceApplyJob), route.state ]).to eq([ nil, "applied" ])
    end
  end

  it "adds no hostname in one root when the tunnel's plan, or the sign-in, isn't as it was once that is applied" do
    tunnel_on!(web, name: "payments")
    change = put_online
    propose(change)
    json = JSON.parse(fake.join("payments.after.json").read)
    json["resource_changes"].first["change"]["after"]["ttl"] = 60
    answer("payments.after.json", json.to_json)
    expect(apply(change).failure_said).to start_with("web-1's tunnel isn't planned as it was before the sign-in was set up: nothing more was changed")
    expect(done).to eq(%w[sign-in])
    expect(change).to have_attributes(state: "failed", signed_in?: true)

    plans!(change)
    FileUtils.cp(fake.join("payments.json"), fake.join("payments.after.json"))
    again(change)
    apply(change)
    expect([ change.failure, done ]).to eq([ "shop.example.net's sign-in isn't all in place: the hostname wasn't added", %w[sign-in] ])
  end

  describe "a sign-in's plan that isn't its own" do
    def refused(&change_it)
      change = put_online
      plans!(change)
      json = JSON.parse(fake.join("sign_in.json").read)
      change_it.call(json)
      answer("sign_in.json", json.to_json)
      perform("service_propose", Runs::ServiceProposeJob)
      change.reload.failure.tap { change.update_columns(state: "rejected") }
    end

    before { tunnel_on!(edge, name: "edge") }

    it "is refused: anything elsewhere, anything taken away, none for the hostname, or half a plan" do
      expect(refused { _1["resource_changes"] << planned("module.web-1.vsphere_virtual_machine.this", "update") }).to start_with("the plan would also update module.web-1.vsphere_virtual_machine.this, which putting an app online never does")
      expect(refused { _1["resource_changes"].last["change"]["actions"] = %w[delete create] }).to include("delete and create module.access_control_web-1")
      expect(refused { |json| json.merge!("resource_changes" => [], "planned_values" => {}) }).to eq("the plan doesn't put a sign-in in front of shop.example.net: nothing was changed")
      expect(refused { _1["errored"] = true }).to eq("Terraform stopped before it planned the sign-in: nothing was changed")
    end

    it "is refused where Cloudflare has an application for the hostname that was made outside op-works" do
      stub_request(:get, "#{access}/apps?per_page=50&page=1").to_return(json({ result: [ { domain: "shop.example.net" } ], result_info: { total_pages: 1 } }))
      expect(refused { nil }).to start_with("Cloudflare already has an Access application for shop.example.net, made outside op-works")
      # Nor for a path of it, which it would leave to that one, however Cloudflare lists it. Another hostname's is nobody's matter.
      [ { domain: "shop.example.net/admin" }, { domain: "x.example.net", self_hosted_domains: [ "x.example.net", "Shop.example.net/admin" ] }, { destinations: [ { type: "public", uri: "shop.example.net/admin" } ] } ].each do |app|
        stub_request(:get, "#{access}/apps?per_page=50&page=1").to_return(json({ result: [ app, { domain: "myshop.example.net" } ], result_info: { total_pages: 1 } }))
        expect(refused { nil }).to start_with("Cloudflare already has an Access application for shop.example.net/admin, made outside op-works")
      end
    end
  end
end
