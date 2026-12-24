require "rails_helper"

# Moving a tenant's VMs' own access files into the tenant's one file (ACCESS-PORTS, migration): one change per tenant
# whose plan may only move and update in place, each grant a target keeping its id, each object moved by address.
RSpec.describe AccessMigration do
  let(:operator) { create(:operator) }
  let!(:shadetree) { new_tenant!("shadetree", posture: "protected") }
  let!(:stg) { placed_vm!("shadetree", "stg-shadetree") }
  let!(:prod) { placed_vm!("shadetree", "prod-shadetree") }
  # main's access_stg-shadetree.tf, and a second VM's file granting from the same source and a tenant.
  let(:stg_state) do
    { "network" => "tenant", "tenant" => "shadetree", "host" => "stg-shadetree-vm.hostilecity.net",
      "exposures" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" }, "unused" => { "ports" => [ "8000:8010" ], "protocol" => "UDP" } },
      "grants" => [ { "id" => "g7554d1", "exposure" => "https", "from" => "instance", "source" => "lb", "source_host" => "lb.hostilecity.net", "source_network" => "protected", "reason" => "tunnel" } ],
      "egress" => [ { "id" => "e28b23c", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP" }, { "id" => "e5b7777", "alias" => "Stripe", "ports" => "443", "protocol" => "TCP" } ] }
  end
  let(:prod_state) do
    { "network" => "tenant", "tenant" => "shadetree", "host" => "prod-shadetree-vm.hostilecity.net", "exposures" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } },
      "grants" => [ { "id" => "g000002", "exposure" => "https", "from" => "instance", "source" => "lb", "source_host" => "lb.hostilecity.net", "source_network" => "protected", "reason" => "smoke" },
                    { "id" => "g000003", "exposure" => "https", "from" => "network", "source" => "public" },
                    { "id" => "g000004", "exposure" => "https", "from" => "tenant", "source" => "fleet" } ],
      "egress" => [] }
  end

  before do
    vm_file!("stg-shadetree", stg_state, at: 2.days.ago)
    vm_file!("prod-shadetree", prod_state, at: 2.days.ago)
  end

  def migration = described_class.new(tenant: shadetree)

  it "makes one rule per source, each grant a target keeping its id, and keeps every port and egress rule as they were" do
    state = migration.state
    expect(state["vms"].keys).to eq(%w[prod-shadetree stg-shadetree])
    expect(state["vms"]["stg-shadetree"]["ports"].keys).to eq(%w[https unused]) # kept until the next write
    lb, public_net, fleet = state["rules"].sort_by { _1["from"] }.values_at(0, 1, 2)
    expect(state["rules"].map { _1.values_at("from", "source") }).to eq([ %w[instance lb], %w[network public], %w[tenant fleet] ])
    lb = state["rules"].first
    expect(lb).to include("source_host" => "lb.hostilecity.net", "source_network" => "protected", "reason" => "smoke; tunnel")
    expect(lb["targets"]).to eq([ { "id" => "g000002", "vm" => "prod-shadetree", "port" => "https" }, { "id" => "g7554d1", "vm" => "stg-shadetree", "port" => "https" } ])
    expect([ public_net, fleet ].map { _1["targets"].sole["id"] }).to contain_exactly("g000003", "g000004")
    expect(state["egress"].map { _1["id"] }).to eq(%w[e28b23c e5b7777])
  end

  it "moves every object of the old modules to its address in the tenant's" do
    to = "module.access_tenant_shadetree"
    expect(migration.moved).to eq([
      { "from" => "module.access_prod-shadetree.opnsense_firewall_alias.host", "to" => %(#{to}.opnsense_firewall_alias.hosts["prod-shadetree"]) },
      { "from" => %(module.access_prod-shadetree.opnsense_firewall_alias.ports["https"]), "to" => %(#{to}.opnsense_firewall_alias.ports["prod-shadetree/https"]) },
      { "from" => %(module.access_prod-shadetree.opnsense_firewall_alias.sources["g000002"]), "to" => %(#{to}.opnsense_firewall_alias.sources["g000002"]) },
      { "from" => %(module.access_prod-shadetree.opnsense_firewall_filter.instance_grants["g000002"]), "to" => %(#{to}.opnsense_firewall_filter.targets["g000002"]) },
      { "from" => %(module.access_prod-shadetree.opnsense_firewall_filter.network_grants["g000003"]), "to" => %(#{to}.opnsense_firewall_filter.targets["g000003"]) },
      { "from" => %(module.access_prod-shadetree.opnsense_firewall_filter.tenant_grants["g000004"]), "to" => %(#{to}.opnsense_firewall_filter.targets["g000004"]) },
      { "from" => "module.access_stg-shadetree.opnsense_firewall_alias.host", "to" => %(#{to}.opnsense_firewall_alias.hosts["stg-shadetree"]) },
      { "from" => %(module.access_stg-shadetree.opnsense_firewall_alias.ports["https"]), "to" => %(#{to}.opnsense_firewall_alias.ports["stg-shadetree/https"]) },
      { "from" => %(module.access_stg-shadetree.opnsense_firewall_alias.ports["unused"]), "to" => %(#{to}.opnsense_firewall_alias.ports["stg-shadetree/unused"]) },
      { "from" => %(module.access_stg-shadetree.opnsense_firewall_alias.sources["g7554d1"]), "to" => %(#{to}.opnsense_firewall_alias.sources["g7554d1"]) },
      { "from" => %(module.access_stg-shadetree.opnsense_firewall_filter.instance_grants["g7554d1"]), "to" => %(#{to}.opnsense_firewall_filter.targets["g7554d1"]) },
      { "from" => %(module.access_stg-shadetree.opnsense_firewall_filter.egress["e28b23c"]), "to" => %(#{to}.opnsense_firewall_filter.egress["e28b23c"]) },
      { "from" => %(module.access_stg-shadetree.opnsense_firewall_filter.egress["e5b7777"]), "to" => %(#{to}.opnsense_firewall_filter.egress["e5b7777"]) }
    ])
    # The tenant's file declares each object at the address moved to, and the alias names the old files had.
    content = migration.file.content
    expect(content).to include(%("opw_stg_shadetree_https_f41029"), %(source_alias = "opw_stg_shadetree_g7554d_03713f"))
  end

  it "proposes one change that writes the tenant's file and deletes the VMs', saving their exposures as exposed ports" do
    change = migration.submit!(actor: operator)
    expect(change).to have_attributes(kind: "access_migrate", root: "network", target_path: "tf-config/projects/network/access_tenant_shadetree.tf",
                                      title: "Move shadetree's rules into its own access file")
    expect(change.paths).to eq(%w[tf-config/projects/network/access_tenant_shadetree.tf tf-config/projects/network/access_prod-shadetree.tf tf-config/projects/network/access_stg-shadetree.tf])
    expect(change.file_operations.drop(1).map(&:first)).to eq(%i[delete delete])
    expect(stg.port_exposures.map { [ _1.name, _1.label ] }).to eq([ [ "https", "443/tcp" ], [ "unused", "8000-8010/udp" ] ])
    expect(AuditEvent.where(action: Audit::Actions::EXPOSURE_ADDED).count).to eq(3)
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_PROPOSED).last.changeset).to include("tenant" => "shadetree", "moved" => 13)
    expect(migration.refusal).to eq("Change ##{change.id} for shadetree's rules is still open: finish it first.")
    expect(TenantAccessRequest.new(tenant: shadetree).refusal).to eq("Change ##{change.id} moves shadetree's rules into its own file: change them once it's applied.")

    # Merged: the VMs' files are gone from main, the tenant's is there.
    change.update!(state: "applied", merge_sha: "f" * 40, merged_at: Time.current)
    expect(ChangeRequest.access_state(stg)).to be_nil
    expect(ChangeRequest.access_states.keys).not_to include("stg-shadetree")
    expect(ChangeRequest.access_states_on_main.keys).not_to include("stg-shadetree")
    expect(ChangeRequest.tenant_access_state("shadetree")["rules"].size).to eq(3)
    expect(ChangeRequest.tenant_access_states["shadetree"].size).to eq(1)
    expect(ChangeRequest.for_tenant("shadetree", [])).to include(change)
    expect(migration.refusal).to eq("No instance in shadetree has an access file of its own: nothing to move.")
    expect(TenantAccessRequest.new(tenant: shadetree).refusal).to be_nil
    expect(TenantAccess.new(tenant: shadetree, instances: [ stg, prod ]).then { [ _1.grants_in, _1.grants_out ] }).to eq([ 4, 2 ])
  end

  it "says why it can't: a legacy tenant, one not ready, an open VM change, its own file already, a port the console has otherwise" do
    expect(described_class.new(tenant: Tenant.find_by!(key: "legacy/fleet")).refusal).to eq("fleet is a legacy tenant: its instances' access files stay as they are.")
    shadetree.update!(state: "awaiting_assignment")
    expect(migration.refusal).to eq("Tenant shadetree isn't ready yet.")
    shadetree.update!(state: "ready")
    open = ChangeRequest.create!(root: "network", title: "x", kind: "access", files: [ { "access" => { "name" => "stg-shadetree", "state" => stg_state } } ], **ChangeRequest.requested_by(operator))
    expect(migration.refusal).to eq("Change ##{open.id} for stg-shadetree's access is still open: finish it first.")
    open.update!(state: "rejected")
    exposed!(stg, "https", "8443")
    expect(migration.refusal).to eq("stg-shadetree exposes https as 8443/tcp here, but its access file has 443/tcp: remove it from stg-shadetree's page first.")
    stg.port_exposures.delete_all
    exposed!(stg, "https", "443") # the same: kept
    expect(migration.refusal).to be_nil
    allow(ChangeRequest).to receive(:hold_refusal).and_return("Held by move #9.")
    expect(migration.refusal).to eq("Held by move #9.")
    allow(ChangeRequest).to receive(:hold_refusal).and_call_original
    kept = ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "failed", joined_from: { "operations" => [ "x" ] }, **ChangeRequest.requested_by(operator),
                                 files: [ { "tenant_access" => { "tenant" => "shadetree", "state" => { "tenant" => "shadetree", "vms" => {}, "rules" => [], "egress" => [] } } } ])
    expect(migration.refusal).to eq("Change ##{kept.id} for shadetree's rules is still open: finish it first.") # failed, it keeps its rules
    kept.update!(state: "rejected")
    change = migration.submit!(actor: operator)
    expect(stg.port_exposures.count).to eq(2)
    change.update!(state: "applied", merge_sha: "f" * 40, merged_at: Time.current)
    vm_file!("stg-shadetree", stg_state) # written again since, by hand
    expect(migration.refusal).to eq("Tenant shadetree's rules are in its own file already.")
    expect(described_class.new(tenant: shadetree).conflict_message).to eq("Another change for shadetree's rules was opened just now: open it from Activity, or try again.")
  end

  it "refuses grants from one legacy VM that name it differently, and a file naming the tenant whose VM isn't in it" do
    vm_file!("prod-shadetree", prod_state.merge("grants" => [ prod_state["grants"].first.merge("source_network" => "public") ]))
    expect(migration.refusal).to eq("The grants from lb name it differently (lb.hostilecity.net on public, lb.hostilecity.net on protected): make them the same first.")
    vm_file!("prod-shadetree", prod_state)
    gone = placed_vm!("shadetree", "old-shadetree")
    vm_file!("old-shadetree", stg_state.merge("host" => "old-shadetree-vm.hostilecity.net", "grants" => [], "exposures" => {}))
    gone.update!(removed_at: Time.current)
    expect(migration.refusal).to eq("old-shadetree has an access file naming tenant shadetree on main, but isn't one of its instances: remove that file first, so no rule is left behind.")
  end

  it "refuses files the tenant's file can't hold, saying why" do
    shadetree.update!(posture: "private")
    form = migration
    expect(form.submit!(actor: operator)).to be_nil
    expect(form.errors.full_messages.sole).to start_with("The files can't be merged: tenant shadetree is private, which takes grants only from protected tenants:")
  end

  it "cleans migrated notes of control characters, so the tenant's file stays valid HCL" do
    vm_file!("stg-shadetree", stg_state.merge("grants" => [ stg_state["grants"].first.merge("reason" => "tun\bnel\nok") ],
                                              "egress" => [ stg_state["egress"].first.merge("reason" => "err\fors") ]))
    state = migration.state
    expect(state["rules"].find { _1["source"] == "lb" }["reason"]).to eq("smoke; tunnel ok")
    expect(state["egress"].first["reason"]).to eq("errors")
    expect(migration.file.content).not_to match(/(?<!\\)\\[bf]/)
  end

  it "migrates an internet grant's port forward with its WAN port" do
    new_tenant!("web", posture: "public")
    web = placed_vm!("web", "web-1")
    vm_file!("web-1", { "network" => "tenant", "tenant" => "web", "host" => "web-1-vm.hostilecity.net", "exposures" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } },
                        "grants" => [ { "id" => "g000009", "exposure" => "https", "from" => "internet", "wan_port" => 8443 } ], "egress" => [] })
    state = described_class.new(tenant: Tenant.find_by!(key: "web")).state
    expect(state["rules"].sole).to eq("id" => state["rules"].sole["id"], "from" => "internet", "targets" => [ { "id" => "g000009", "vm" => "web-1", "port" => "https", "wan_port" => 8443 } ])
    expect(described_class.new(tenant: Tenant.find_by!(key: "web")).moved.map { _1["to"] }).to include(%(module.access_tenant_web.opnsense_firewall_nat_port_forward.internet["g000009"]),
                                                                                                    %(module.access_tenant_web.opnsense_firewall_filter.internet["g000009"]))
    expect(web.port_exposures).to be_empty
  end
end
