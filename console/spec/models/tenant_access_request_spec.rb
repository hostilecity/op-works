require "rails_helper"

# A tenant's rules (ACCESS-PORTS, FR-6.3, FR-6.5): one operation on its generated access file, proposed in the network
# project or added to its open change; rules target explicit VM ports only.
RSpec.describe TenantAccessRequest do
  let(:operator) { create(:operator) }
  let!(:shadetree) { new_tenant!("shadetree", posture: "protected") }
  let!(:fleet) { new_tenant!("fleet", posture: "public") }
  let!(:stg) { placed_vm!("shadetree", "stg-shadetree") }
  let!(:prod) { placed_vm!("shadetree", "prod-shadetree") }

  before do
    exposed!(stg, "https")
    exposed!(stg, "postgres", "5432")
    exposed!(prod, "https")
  end

  def request(operation, params = {}) = request_for(shadetree, operation, params)

  def request_for(tenant, operation, params = {}) = described_class.new(tenant:, operation:, params:)

  def state_of(change) = change.files.first.dig("tenant_access", "state")

  it "adds a rule from a source to the VM ports picked, copying each port into the file, as a change of the tenant's file" do
    change = request("add_rule", source: "tenant:fleet", targets: [ "stg-shadetree/https", "prod-shadetree/https" ], reason: " health checks ").submit!(actor: operator)
    expect(change).to have_attributes(root: "network", kind: "access", target_path: "tf-config/projects/network/access_tenant_shadetree.tf", title: "Allow tenant fleet into shadetree")
    rule = state_of(change)["rules"].sole
    expect(rule).to include("from" => "tenant", "source" => "fleet", "reason" => "health checks")
    expect(rule["targets"].map { _1.values_at("vm", "port") }).to eq([ %w[stg-shadetree https], %w[prod-shadetree https] ])
    expect(rule["targets"].map { _1["id"] }).to all(match(/\At[0-9a-f]{6}\z/))
    expect(state_of(change)["vms"]).to eq("prod-shadetree" => { "host" => "prod-shadetree-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } },
                                          "stg-shadetree" => { "host" => "stg-shadetree-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } })
    expect(Run.last).to have_attributes(job_type: "propose", root: "network")
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_PROPOSED).last.changeset).to include("operation" => "add_rule", "tenant" => "shadetree")
    expect(described_class.rules_using("shadetree", "stg-shadetree", "https").map { _1["id"] }).to eq([ rule["id"] ])
    expect(described_class.rules_using("shadetree", "stg-shadetree", "postgres")).to eq([])
  end

  it "says why the rules can't change: a legacy tenant, one not ready, VMs with their own files, an open change, a move's hold" do
    legacy = Tenant.find_by!(key: "legacy/fleet")
    expect(request_for(legacy, "add_rule").refusal).to eq("fleet is a legacy tenant: read-only.")
    shadetree.update!(state: "awaiting_assignment")
    expect(request("add_rule").refusal).to eq("Tenant shadetree isn't ready yet: change its rules once it is.")
    shadetree.update!(state: "ready")
    vm_file!("stg-shadetree", { "network" => "tenant", "tenant" => "shadetree", "host" => "stg-shadetree-vm.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => [] })
    expect(request("add_rule").refusal).to eq("stg-shadetree still has its own access file: move its rules into tenant shadetree's first.")
    vm_file!("prod-shadetree", { "network" => "tenant", "tenant" => "shadetree", "host" => "prod-shadetree-vm.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => [] })
    expect(request("add_rule").refusal).to eq("prod-shadetree and stg-shadetree still have their own access files: move their rules into tenant shadetree's first.")
    ChangeRequest.where(kind: "access").delete_all

    change = request("add_rule", source: "tenant:fleet", targets: [ "stg-shadetree/https" ]).submit!(actor: operator)
    change.update!(joined_from: nil) # one a worker from before 2026-12-23 is preparing, which wouldn't look for more
    expect(request("note").refusal).to eq("Change ##{change.id} for shadetree's rules is being planned: add to it once its plan waits for approval.")
    change.update!(state: "applying", approved_plan_hash: "p" * 64)
    expect(request("note").refusal).to eq("Change ##{change.id} for shadetree's rules is being applied: change them again once it's done.")
    change.update!(state: "failed", merge_sha: "e" * 40, merged_at: Time.current)
    expect(request("note").refusal).to eq("Change ##{change.id} for shadetree's rules is still open.")
    change.update!(state: "applied")
    allow(ChangeRequest).to receive(:hold_refusal).and_return("Held by move #9.")
    expect(request("note").refusal).to eq("Held by move #9.")
  end

  describe "with rules on main" do
    let(:lb) { legacy_vm!("lb") }
    let(:rule) { { "id" => "r000001", "from" => "instance", "source" => lb.name, "source_host" => "lb.hostilecity.net", "source_network" => "protected", "reason" => "tunnel", "targets" => [ { "id" => "g7554d1", "vm" => "stg-shadetree", "port" => "https" } ] } }
    let(:state) do
      { "vms" => { "stg-shadetree" => { "host" => "stg-shadetree-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
        "rules" => [ rule ], "egress" => [ { "id" => "e000001", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP" } ],
        "moved" => [ { "from" => "module.access_stg-shadetree.opnsense_firewall_alias.host", "to" => 'module.access_tenant_shadetree.opnsense_firewall_alias.hosts["stg-shadetree"]' } ] }
    end

    before { tenant_file!("shadetree", state) }

    it "edits a rule's targets, keeping each it had by its id, and drops a migration's moved blocks" do
      change = request("edit_rule", id: "r000001", targets: [ "stg-shadetree/https", "prod-shadetree/https" ], reason: "tunnel and smoke").submit!(actor: operator)
      expect(change.title).to eq("Edit lb's rule in shadetree")
      edited = state_of(change)
      expect(edited["rules"].sole["targets"].first).to eq("id" => "g7554d1", "vm" => "stg-shadetree", "port" => "https")
      expect(edited["rules"].sole["targets"].last).to include("vm" => "prod-shadetree", "port" => "https")
      expect(edited["rules"].sole["reason"]).to eq("tunnel and smoke")
      expect(edited["moved"]).to eq([])
      expect(edited["vms"].keys).to eq(%w[prod-shadetree stg-shadetree])
    end

    it "removes a rule when every target is unticked, or by Remove, and deletes the file once nothing is left" do
      untick = request("edit_rule", id: "r000001", targets: [])
      expect(untick.submit!(actor: operator).title).to eq("Remove lb's rule in shadetree")
      expect(state_of(ChangeRequest.last)["rules"]).to eq([])
      ChangeRequest.last.update!(state: "rejected")

      tenant_file!("shadetree", state.merge("egress" => []))
      removed = request("remove_rule", id: "r000001").submit!(actor: operator)
      expect(removed.files).to eq([ { "delete" => "tf-config/projects/network/access_tenant_shadetree.tf" } ])
      removed.update!(state: "rejected")
      gone = request("remove_rule", id: "r000009")
      expect(gone.submit!(actor: operator)).to be_nil
      expect(gone.errors.full_messages).to eq([ "That rule isn't there any more" ])
      expect(request("edit_rule", id: "r000009", targets: []).tap(&:valid?).errors.full_messages).to eq([ "That rule isn't there any more" ])
    end

    it "edits a note of a rule or an outbound rule, and refuses one that changes nothing" do
      change = request("note", id: "e000001", reason: "Errors").submit!(actor: operator)
      expect(change.title).to eq("Edit a note in shadetree's rules")
      expect(state_of(change)["egress"].sole["reason"]).to eq("Errors")
      change.update!(state: "rejected")
      tenant_file!("shadetree", state.except("moved").merge("vms" => state["vms"]))
      same = request("note", id: "r000001", reason: "tunnel")
      expect(same.submit!(actor: operator)).to be_nil
      expect(same.errors.full_messages).to eq([ "That changes nothing." ])
      expect(request("note", id: "r000009").tap(&:valid?).errors.full_messages).to eq([ "That rule isn't there any more" ])
    end

    it "refuses a second rule from a source that has one: it is edited instead" do
      again = request("add_rule", source: "instance:lb", targets: [ "prod-shadetree/https" ])
      expect(again.submit!(actor: operator)).to be_nil
      expect(again.errors.full_messages).to eq([ "Lb has a rule already: edit it" ])
    end

    it "adds a rule to each of several aliases as adding them one by one would, and none if any is refused" do
      %w[Sentry Stripe Zone].each { OpnsenseAlias.create!(name: _1, alias_type: "host", description: "#{_1} API", seen_at: Time.current) }
      kept = ->(change) { state_of(change).merge("egress" => state_of(change)["egress"].map { _1.except("id") }) }
      ports = { ports: "8000-8010", protocol: "UDP" }
      single = %w[Stripe Zone].map { |name| request("egress", aliases: [ name ], **ports).submit!(actor: operator).tap { _1.update_columns(state: "waiting_for_approval", pr_number: 7, head_sha: "b" * 40) } }.last
      one_by_one = kept.(single)
      single.update!(state: "rejected")
      together = request("egress", aliases: [ "Stripe", "Zone", "Stripe", "" ], **ports).submit!(actor: operator)
      expect(kept.(together)).to eq(one_by_one)
      expect(together.title).to eq("Allow shadetree out to Stripe and Zone")
      together.update!(state: "rejected")

      refused = request("egress", aliases: %w[Sentry Stripe Nope], ports: "443", protocol: "TCP")
      expect { expect(refused.submit!(actor: operator)).to be_nil }.not_to change(ChangeRequest, :count)
      expect(refused.errors.full_messages).to eq([ "Tenant shadetree already reaches Sentry on 443/tcp; Nope isn't an alias OPNsense listed at the last sync: make it in OPNsense, then Sync now" ])
      expect(request("egress", aliases: [], ports: "443", protocol: "TCP").tap(&:valid?).errors.full_messages).to eq([ "Choose at least one alias" ])
    end

    it "names the first of many aliases in the title" do
      names = (1..15).map { "Some_long_alias_name_#{_1}" }
      names.each { OpnsenseAlias.create!(name: _1, alias_type: "host", seen_at: Time.current) }
      change = request("egress", aliases: names, ports: "443", protocol: "TCP").submit!(actor: operator)
      expect(change.title).to eq("Allow shadetree out to Some_long_alias_name_1 and 14 more aliases")
      expect(state_of(change)["egress"].size).to eq(16)
    end

    it "adds and removes outbound rules to the aliases OPNsense listed" do
      OpnsenseAlias.create!(name: "Stripe", alias_type: "host", description: "Payments", seen_at: Time.current)
      change = request("egress", aliases: [ "Stripe" ], ports: "443", protocol: "TCP").submit!(actor: operator)
      expect(change.title).to eq("Allow shadetree out to Stripe")
      expect(state_of(change)["egress"].last).to include("alias" => "Stripe", "ports" => "443", "reason" => "Payments")
      change.update!(state: "rejected")
      OpnsenseAlias.create!(name: "Sentry", alias_type: "host", seen_at: Time.current)
      held = request("egress", aliases: [ "Sentry" ], ports: "443", protocol: "TCP")
      expect(held.tap(&:valid?).errors.full_messages).to eq([ "Tenant shadetree already reaches Sentry on 443/tcp" ])
      missing = request("egress", aliases: [ "Nope" ], ports: "443", protocol: "TCP")
      expect(missing.tap(&:valid?).errors.full_messages).to eq([ "Nope isn't an alias OPNsense listed at the last sync: make it in OPNsense, then Sync now" ])
      OpnsenseAlias.record!([ { "name" => "Sentry", "type" => "host" } ]) # the last sync no longer lists Stripe
      gone = request("egress", aliases: [ "Stripe" ], ports: "443", protocol: "TCP")
      expect(gone.tap(&:valid?).errors.full_messages).to eq([ "Stripe isn't an alias OPNsense listed at the last sync: make it in OPNsense, then Sync now" ])
      udp = request("egress", aliases: [ "Sentry" ], ports: "443", protocol: "UDP").submit!(actor: operator)
      expect(state_of(udp)["egress"].map { _1.values_at("alias", "ports", "protocol") }).to eq([ %w[Sentry 443 TCP], %w[Sentry 443 UDP] ])
      udp.update!(state: "rejected")
      [ "", "https", "70000", "443,80", "8010-8000" ].each do |ports|
        expect(request("egress", aliases: [ "Sentry" ], ports:, protocol: "TCP").tap(&:valid?).errors.full_messages).to eq([ "The port must be a port or a range" ])
      end
      off = request("unegress", id: "e000001").submit!(actor: operator)
      expect(off.title).to eq("Stop shadetree's outbound rule to an alias")
      expect(state_of(off)["egress"]).to eq([])
      off.update!(state: "rejected")
      expect(request("unegress", id: "e000009").tap(&:valid?).errors.full_messages).to eq([ "That outbound rule isn't there any more" ])
    end

    it "joins the open change while it waits for approval, and says so on its button" do
      change = request("note", id: "e000001", reason: "Errors").submit!(actor: operator)
      change.update!(state: "waiting_for_approval", pr_number: 74, head_sha: "a" * 40, plan_hash: "p" * 64)
      form = request("edit_rule", id: "r000001", targets: [ "stg-shadetree/https", "prod-shadetree/https" ])
      expect(form.submit_label).to eq("Add to change ##{change.id}")
      expect(form.submit!(actor: operator)).to eq(change)
      expect(change.reload).to have_attributes(state: "proposing", title: "Edit a note in shadetree's rules; edit lb's rule in shadetree")
      expect(state_of(change)["egress"].sole["reason"]).to eq("Errors") # the change's file, not main's
      expect(change.joined_from).to eq("operations" => [ "Edit a note in shadetree's rules", "Edit lb's rule in shadetree" ])
      expect(AuditEvent.where(action: Audit::Actions::CHANGE_JOINED).count).to eq(1)
      expect(request("note").submit_label).to eq("Add to change ##{change.id}") # and while it is prepared again

      change.update!(state: "waiting_for_approval", joined_from: nil, title: "y" * 110)
      expect(request("note", id: "r000001", reason: "z").submit!(actor: operator).title).to eq("Change tenant shadetree's rules")
    end

    it "joins the change while it is being prepared, starting no run of its own, by two operators at once and a dozen times" do
      change = request("note", id: "e000001", reason: "Errors").submit!(actor: operator)
      expect(change).to be_proposing
      other = create(:operator, email: "other@example.com")
      %w[One Two Three].each { OpnsenseAlias.create!(name: _1, alias_type: "host", seen_at: Time.current) }
      first, second = %w[One Two].map { |name| request("egress", aliases: [ name ], ports: "443", protocol: "TCP").tap(&:valid?) } # both looked before either sent
      expect([ first.submit!(actor: operator), second.submit!(actor: other) ]).to eq([ change, change ])
      9.times { |i| request("egress", aliases: [ "Three" ], ports: (8000 + i).to_s, protocol: "TCP").submit!(actor: operator) }
      expect(state_of(change.reload)["egress"].map { _1["alias"] }).to eq([ "Sentry", "One", "Two", *[ "Three" ] * 9 ])
      expect(state_of(change)["egress"].first["reason"]).to eq("Errors")
      gone = state_of(change)["egress"].last["id"]
      expect(request("unegress", id: gone).submit!(actor: operator)).to eq(change)
      expect(state_of(change.reload)["egress"].map { _1["id"] }).not_to include(gone)
      expect(Run.where(job_type: "propose").count).to eq(1)
      expect(change.approve!(actor: operator, plan_hash: "p" * 64)).to be(false)
      expect(ChangeRequest.pending).to eq([ change ])
    end

    it "takes several aliases in one go while it is being prepared, or none when another operator took one just before" do
      change = request("note", id: "e000001", reason: "Errors").submit!(actor: operator)
      %w[One Two Three].each { OpnsenseAlias.create!(name: _1, alias_type: "host", description: "#{_1} API", seen_at: Time.current) }
      several = -> { request("egress", aliases: %w[One Two], ports: "443", protocol: "TCP") }
      late = request("egress", aliases: %w[Three Two], ports: "443", protocol: "TCP").tap(&:valid?)
      expect(several.call.submit!(actor: operator)).to eq(change)
      expect(change.reload.joined_from["operations"]).to eq([ "Edit a note in shadetree's rules", "Allow shadetree out to One and Two" ])
      expect(Run.where(job_type: "propose").count).to eq(1)

      expect(late.errors).to be_empty # it fitted when he looked
      expect(late.submit!(actor: create(:operator, email: "other@example.com"))).to be_nil
      expect(late.errors.full_messages).to eq([ "Tenant shadetree already reaches Two on 443/tcp" ])
      expect(state_of(change.reload)["egress"].map { _1.values_at("alias", "reason") }).to eq([ %w[Sentry Errors], [ "One", "One API" ], [ "Two", "Two API" ] ])
    end

    it "takes back the approval of a plan without the rule: whichever of the two comes first, none is approved unseen" do
      change = request("note", id: "e000001", reason: "Errors").submit!(actor: operator)
      change.update!(state: "waiting_for_approval", pr_number: 74, head_sha: "a" * 40, base_sha: "b" * 40, plan_hash: "p" * 64, joined_from: nil)
      page = ChangeRequest.find(change.id) # as the approver's page has it
      form = request("note", id: "r000001", reason: "z")
      form.submit!(actor: operator)
      expect(page.approve!(actor: operator, plan_hash: "p" * 64)).to be(false)

      change.reload.update!(state: "waiting_for_approval", joined_from: nil)
      late = request("note", id: "e000001", reason: "later").tap(&:valid?)
      expect(change.approve!(actor: operator, plan_hash: "p" * 64)).to be(true)
      expect(late.submit!(actor: operator)).to be_nil
      expect(late.errors.full_messages).to eq([ "Change ##{change.id} for shadetree's rules is being applied: change them again once it's done." ])
    end

    it "joins one that couldn't be prepared, whose rules a new change would leave behind, and tries it again" do
      change = request("note", id: "e000001", reason: "Errors").submit!(actor: operator)
      change.failed!(from: "proposing", message: "git clone exited with status 128")
      expect(change.reload).to have_attributes(state: "failed", plan_again?: true, replan?: true)
      expect(ChangeRequest.plan_again).to eq([ change ])
      expect(request("note", id: "r000001", reason: "z").submit!(actor: operator)).to eq(change)
      expect(change.reload).to have_attributes(state: "proposing", failure: nil)
      expect(state_of(change)["egress"].sole["reason"]).to eq("Errors")
      expect(Run.where(job_type: "propose").count).to eq(2)

      change.update!(state: "failed", pr_number: 74, head_sha: "a" * 40, replan_head_sha: "a" * 40, joined_from: nil) # pushed, and its plan refused
      expect(request("note", id: "r000001", reason: "y").submit!(actor: operator)).to eq(change)
      expect(change.reload).to have_attributes(state: "proposing", replan_head_sha: nil, joined_from: { "operations" => [ "Edit a note in shadetree's rules" ] })
      change.update!(state: "failed")
      expect(change.reject!(actor: operator)).to be(true)
      expect(change.reload.joined_from).to be_nil
      expect(request("note").held.change).to be_nil
    end

    it "joins no approved or merged change, and leaves an approved one out of those that keep their rules" do
      change = request("note", id: "e000001", reason: "Errors").submit!(actor: operator)
      change.update!(state: "failed", pr_number: 74, head_sha: "a" * 40)
      expect(change).to have_attributes(replan?: true)
      expect(ChangeRequest.unprepared_tenant_access("shadetree")).to eq(change)
      change.update!(approved_at: Time.current, approved_head_sha: "a" * 40) # its apply stopped around the merge
      expect(change.replan?).to be(false)
      expect(ChangeRequest.joinable?(change)).to be(false)
      expect(ChangeRequest.unprepared_tenant_access("shadetree")).to be_nil
      change.update!(approved_at: nil, state: "waiting_for_approval", merge_sha: "e" * 40, merged_at: Time.current)
      expect(ChangeRequest.joinable?(change)).to be(false)
    end

    it "plans the pushed head of a change refused before it ever waited when it is tried again, and lets rules join it" do
      change = request("note", id: "e000001", reason: "Errors").submit!(actor: operator)
      change.update!(state: "failed", pr_number: 74, head_sha: nil, replan_head_sha: "a" * 40, joined_from: nil) # as a retire's, from before
      expect(change.plan_again!(actor: operator)).to be(true)
      expect(change.reload).to have_attributes(state: "proposing", head_sha: "a" * 40, replan_head_sha: "a" * 40, joined_from: { "operations" => [] })
      expect(request("note", id: "r000001", reason: "z").submit!(actor: operator)).to eq(change)
    end

    it "refuses a join the open change moved on from in between" do
      change = request("note", id: "e000001", reason: "Errors").submit!(actor: operator)
      change.update!(state: "waiting_for_approval", pr_number: 74, head_sha: "a" * 40, plan_hash: "p" * 64)
      form = request("note", id: "r000001", reason: "z")
      expect(form).to be_valid
      allow_any_instance_of(ChangeRequest).to receive(:lock!) { |open| open.update_columns(state: "applying", approved_plan_hash: "p" * 64) }
      expect(form.submit!(actor: operator)).to be_nil
      expect(form.errors.full_messages).to eq([ "Change ##{change.id} moved on just now: try again." ])
    end

    it "adds another tenant's outbound rule as a target of its rule here, or a new rule" do
      new_rule = request("allow_from", source_tenant: "fleet", target: "stg-shadetree/postgres", reason: "db").submit!(actor: operator)
      expect(new_rule.title).to eq("Allow tenant fleet to stg-shadetree postgres in shadetree")
      expect(state_of(new_rule)["rules"].last).to include("from" => "tenant", "source" => "fleet", "reason" => "db")
      new_rule.update!(state: "rejected")
      tenant_file!("shadetree", state.merge("rules" => [ rule, { "id" => "r000002", "from" => "tenant", "source" => "fleet", "targets" => [ { "id" => "t000001", "vm" => "stg-shadetree", "port" => "https" } ] } ]))
      more = request("allow_from", source_tenant: "fleet", target: "stg-shadetree/postgres").submit!(actor: operator)
      expect(state_of(more)["rules"].last["targets"].map { _1["port"] }).to eq(%w[https postgres])
      more.update!(state: "rejected")
      held = request("allow_from", source_tenant: "fleet", target: "stg-shadetree/https")
      expect(held.tap(&:valid?).errors.full_messages).to eq([ "Tenant fleet reaches stg-shadetree https already" ])
    end
  end

  describe "sources and targets" do
    def refused(params, tenant = shadetree) = request_for(tenant, "add_rule", params).tap(&:valid?).errors.full_messages

    it "takes the sources the tenant's posture takes, and refuses the tenant itself" do
      expect(refused(source: "tenant:shadetree", targets: [ "stg-shadetree/https" ])).to eq([ "Same tenant: already allowed" ])
      expect(refused(source: "tenant:nobody", targets: [ "stg-shadetree/https" ])).to eq([ "Nobody isn't a ready tenant" ])
      expect(refused(source: "tenant:", targets: [])).to eq([ "That isn't a ready tenant" ])
      expect(refused(source: "internet:", targets: [ "stg-shadetree/https" ])).to eq([ "Protected never takes internet traffic. Use the Cloudflare tunnel on lb" ])
      expect(refused(source: "network:moon", targets: [])).to eq([ "Moon isn't a legacy /24" ])
      expect(refused(source: "moon:x", targets: [])).to eq([ "Choose a source" ])
      expect(refused(source: "network:public", targets: [])).to eq([ "Choose at least one target" ])
      shadetree.update!(posture: "private")
      expect(refused(source: "network:public", targets: [ "stg-shadetree/https" ])).to eq([ "Private takes only protected tenants. Move the source into one first" ])
    end

    it "takes a VM on a legacy /24 by its network, never one in a tenant or one whose network isn't known" do
      lb = legacy_vm!("lb")
      change = request("add_rule", source: "instance:lb", targets: [ "stg-shadetree/https" ]).submit!(actor: operator)
      expect(state_of(change)["rules"].sole).to include("source" => "lb", "source_host" => "lb.hostilecity.net", "source_network" => "protected")
      change.update!(state: "rejected")
      expect(refused(source: "instance:prod-shadetree", targets: [ "stg-shadetree/https" ])).to eq([ "Prod-shadetree is in a tenant: pick its tenant, since OPNsense can't tell one instance in a tenant from another" ])
      expect(refused(source: "instance:ghost", targets: [ "stg-shadetree/https" ])).to eq([ "Ghost isn't an instance a rule can come from" ])
      lb.update!(network: nil)
      expect(refused(source: "instance:lb", targets: [ "stg-shadetree/https" ])).to eq([ "The console doesn't know which legacy /24 lb is on" ])
    end

    it "targets only ports the tenant's own VMs expose, once they have a DNS record" do
      other = placed_vm!("fleet", "fleet-api")
      exposed!(other, "https")
      expect(refused(source: "network:public", targets: [ "fleet-api/https" ])).to eq([ "Fleet-api isn't an instance in tenant shadetree" ])
      expect(refused(source: "network:public", targets: [ "stg-shadetree/metrics" ])).to eq([ "Stg-shadetree doesn't expose metrics: expose it on its page first" ])
      expect(refused(source: "network:public", targets: [ "/" ])).to eq([ "That instance isn't an instance in tenant shadetree" ])
      prod.update!(in_state: false)
      expect(refused(source: "network:public", targets: [ "prod-shadetree/https" ])).to eq([ "Prod-shadetree has no DNS record yet: add rules to it once main is applied" ])
    end

    it "gives each internet target its own WAN port, never one another file forwards" do
      web = new_tenant!("web", posture: "public")
      one = placed_vm!("web", "web-1")
      two = placed_vm!("web", "web-2")
      exposed!(one, "https")
      exposed!(two, "https")
      exposed!(two, "range", "8000:8010")
      change = request_for(web, "add_rule", { source: "internet:", targets: [ "web-1/https", "web-2/https" ], wan_ports: { "web-1/https" => "8443", "web-2/https" => "9443" } }).submit!(actor: operator)
      expect(change.title).to eq("Allow the internet into web")
      expect(state_of(change)["rules"].sole["targets"].map { _1["wan_port"] }).to eq([ 8443, 9443 ])
      change.update!(state: "applied", merge_sha: "f" * 40, merged_at: Time.current)

      rule_id = state_of(change)["rules"].sole["id"]
      kept = request_for(web, "edit_rule", { id: rule_id, targets: [ "web-1/https" ], wan_ports: { "web-1/https" => "" } }).submit!(actor: operator)
      expect(state_of(kept)["rules"].sole["targets"].sole["wan_port"]).to eq(8443)
      kept.update!(state: "rejected")
      expect(request_for(web, "edit_rule", { id: rule_id, targets: [ "web-1/https", "web-2/range" ], wan_ports: { "web-2/range" => "7000" } }).tap(&:valid?).errors.full_messages)
        .to eq([ "An internet target needs one port, not a range or list" ])
      expect(refused({ source: "internet:", targets: [ "web-1/https" ] }, web)).to eq([ "The internet has a rule already: edit it" ])

      other = new_tenant!("shop", posture: "public")
      exposed!(placed_vm!("shop", "shop-1"), "https")
      expect(refused({ source: "internet:", targets: [ "shop-1/https" ] }, other)).to eq([ "Give shop-1's https a WAN port" ])
      expect(refused({ source: "internet:", targets: [ "shop-1/https" ], wan_ports: { "shop-1/https" => "8443" } }, other))
        .to eq([ "WAN port 8443 is forwarded already (tenant web's rules): two forwards of one port conflict" ])
      unprepared = request_for(web, "edit_rule", { id: rule_id, targets: [ "web-1/https" ], wan_ports: { "web-1/https" => "8555" } }).submit!(actor: operator)
      unprepared.failed!(from: "proposing", message: "git clone exited with status 128")
      expect(state_of(unprepared)["rules"].sole["targets"].sole["wan_port"]).to eq(8555)
      expect(refused({ source: "internet:", targets: [ "shop-1/https" ], wan_ports: { "shop-1/https" => "8555" } }, other)).to be_present
      vm_file!("legacy-web", { "network" => "public", "host" => "legacy-web.hostilecity.net", "exposures" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } },
                               "grants" => [ { "id" => "g000001", "exposure" => "https", "from" => "internet", "wan_port" => 7443 } ], "egress" => [] })
      expect(refused({ source: "internet:", targets: [ "shop-1/https" ], wan_ports: { "shop-1/https" => "7443" } }, other))
        .to eq([ "WAN port 7443 is forwarded already (legacy-web's access file): two forwards of one port conflict" ])
    end

    it "refuses an operation it doesn't know" do
      expect(request("moon").tap(&:valid?).errors.full_messages).to eq([ "Choose what to change." ])
      expect(described_class.source_label("from" => "network", "source" => "public")).to eq("the legacy public /24")
      expect(request("remove_rule", id: "r000009").send(:title)).to eq("Remove a rule in shadetree")
      expect(described_class.new(tenant: shadetree).conflict_message).to eq("Another change for shadetree's rules was opened just now: open it from Activity, or try again.")
    end
  end

  it "declares a targeted VM by the file's copy once the console no longer finds it" do
    tenant_file!("shadetree", { "vms" => { "gone" => { "host" => "gone-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
                                "rules" => [ { "id" => "r000001", "from" => "network", "source" => "public", "targets" => [ { "id" => "t000001", "vm" => "gone", "port" => "https" } ] } ] })
    change = request("note", id: "r000001", reason: "kept").submit!(actor: operator)
    expect(state_of(change)["vms"]).to eq("gone" => { "host" => "gone-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } })
  end
end
