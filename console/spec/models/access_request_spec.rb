require "rails_helper"

# One change to an instance's access (ACCESS-POLICIES, FR-6.2, FR-6.3, FR-6.5), proposed in the network project.
RSpec.describe AccessRequest do
  let(:operator) { create(:operator) }
  let(:fleet) { Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, dns_name: "fleet-vm.hostilecity.net") }
  let!(:ci) { Instance.create!(tenant: "legacy/platform", name: "ci", address: "module.ci", in_git: true, in_state: true, dns_name: "ci-vm.hostilecity.net") }

  def request(operation, params = {}) = described_class.new(instance: fleet, operation:, params:)

  # main has the state a merged access change left.
  def merged(state)
    ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "applied", merge_sha: "c" * 40, merged_at: Time.current,
                          files: [ { "access" => { "name" => "fleet", "state" => state } } ], **ChangeRequest.requested_by(operator))
  end

  def generated(instance, network)
    ChangeRequest.create!(root: instance.tenant, title: "x", kind: "request", state: "applied", merge_sha: "d" * 40, merged_at: Time.current,
                          files: [ { "write" => { "name" => instance.name, "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
                                                  "image_ovf" => "/rails/storage/images/d.ova", "network" => network } } ], **ChangeRequest.requested_by(operator))
  end

  def base = { "network" => "protected", "host" => "fleet-vm.hostilecity.net", "exposures" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } }, "grants" => [], "egress" => [] }

  it "exposes ports on an instance whose network it knows, as a change of its access file in the network project" do
    generated(fleet, "protected")
    change = request("expose", name: "postgres", ports: "5432", protocol: "TCP").submit!(actor: operator)
    expect(change).to have_attributes(root: "network", kind: "access", target_path: "tf-config/projects/network/access_fleet.tf", instance_name: "fleet",
                                      title: "Expose postgres on fleet")
    expect(change.files.first["access"]["state"]).to include("network" => "protected", "exposures" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } })
    expect(Run.last).to have_attributes(job_type: "propose", root: "network")
    expect(request("expose", name: "web", ports: "80", protocol: "TCP").refusal).to eq("Change ##{change.id} for fleet's access is being planned: add to it once its plan waits for approval.")
    change.update!(state: "applying", approved_plan_hash: "p" * 64)
    expect(request("expose", name: "web", ports: "80", protocol: "TCP").refusal).to eq("Change ##{change.id} for fleet's access is being applied: change it again once it's done.")
    change.update!(state: "failed", merge_sha: "e" * 40, merged_at: Time.current)
    expect(request("expose", name: "web", ports: "80", protocol: "TCP").refusal).to eq("Change ##{change.id} for fleet's access is still open.")
  end

  describe "rules (ACCESS-V3)" do
    before { merged(base) }

    def files_of(change) = change.files.first.dig("access", "state")

    it "exposes a port and allows its source in one change, reusing a port exposed already by its name" do
      change = request("add_inbound", name: "https", ports: "443", protocol: "TCP", from: "network", source: "public", reason: " tunnel ").submit!(actor: operator)
      expect(change.title).to eq("Allow network public on 443/tcp into fleet")
      expect(files_of(change)["exposures"]).to eq("https" => { "ports" => [ "443" ], "protocol" => "TCP" }, "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" })
      expect(files_of(change)["grants"].sole).to include("exposure" => "https", "from" => "network", "source" => "public", "reason" => "tunnel")
      change.update!(state: "rejected")

      reused = request("add_inbound", name: "db", ports: "5432", protocol: "TCP", from: "network", source: "public").submit!(actor: operator)
      expect(files_of(reused)["exposures"].keys).to eq([ "postgres" ])
      expect(files_of(reused)["grants"].sole).to include("exposure" => "postgres")
      reused.update!(state: "rejected")

      taken = request("add_inbound", name: "postgres", ports: "6000", protocol: "TCP", from: "network", source: "public")
      expect(taken.submit!(actor: operator)).to be_nil
      expect(taken.errors.full_messages).to eq([ "Postgres is exposed already on other ports: give this port another name" ])
      none = request("add_inbound", name: "x", ports: " ", protocol: "TCP", from: "network", source: "public")
      expect(none.submit!(actor: operator)).to be_nil
      expect(none.errors.full_messages).to eq([ "Choose the ports, such as 443 or 8000-8010" ])
      forward = request("add_inbound", name: "https", ports: "443", protocol: "TCP", from: "internet", wan_port: "8443")
      expect(forward.submit!(actor: operator).title).to eq("Allow the internet on 443/tcp into fleet")
    end

    it "refuses the source a second time, and a refused grant leaves no exposure" do
      merged(base.merge("grants" => [ { "id" => "g000001", "exposure" => "postgres", "from" => "network", "source" => "public" } ]))
      again = request("add_inbound", name: "postgres", ports: "5432", protocol: "TCP", from: "network", source: "public")
      expect(again.submit!(actor: operator)).to be_nil
      expect(again.errors.full_messages).to eq([ "That source may reach postgres already" ])
      ghost = request("add_inbound", name: "https", ports: "443", protocol: "TCP", from: "instance", source: "ghost")
      expect { expect(ghost.submit!(actor: operator)).to be_nil }.not_to change(ChangeRequest, :count)
      expect(ghost.errors.full_messages).to eq([ "Ghost isn't an instance a grant can come from" ])
    end

    it "removes a rule, and its port once nobody may reach it; stops exposing a port nobody may reach; and edits a note" do
      merged(base.merge("exposures" => base["exposures"].merge("web" => { "ports" => [ "80" ], "protocol" => "TCP" }),
                        "grants" => [ { "id" => "g000001", "exposure" => "postgres", "from" => "network", "source" => "public" },
                                      { "id" => "g000002", "exposure" => "postgres", "from" => "network", "source" => "private", "reason" => "old" } ],
                        "egress" => [ { "id" => "e000001", "alias" => "github", "ports" => "443", "protocol" => "TCP" } ]))
      one = request("remove_inbound", id: "g000001").submit!(actor: operator)
      expect(one.title).to eq("Remove a rule into fleet")
      expect(files_of(one)).to include("exposures" => include("postgres"), "grants" => [ include("id" => "g000002") ])
      one.update!(state: "rejected")
      merged(files_of(one))
      last = request("remove_inbound", id: "g000002").submit!(actor: operator)
      expect(files_of(last)["exposures"].keys).to eq([ "web" ])
      last.update!(state: "rejected")
      bare = request("remove_inbound", name: "web").submit!(actor: operator)
      expect(bare.title).to eq("Stop exposing web on fleet")
      bare.update!(state: "rejected")
      expect(request("remove_inbound", id: "g999999").tap(&:validate).errors.full_messages).to eq([ "That rule isn't there any more" ])

      note = request("note", id: "e000001", reason: " gems ").submit!(actor: operator)
      expect(note.title).to eq("Edit a note on fleet's access")
      expect(files_of(note)["egress"].sole).to include("reason" => "gems")
      note.update!(state: "rejected")
      expect(request("note", id: "g000002", reason: "old").tap(&:validate).errors.full_messages).to eq([ "That changes nothing." ])
      expect(request("note", id: "nope", reason: "x").tap(&:validate).errors.full_messages).to eq([ "That rule isn't there any more" ])
    end

    it "joins the file's change while it waits for approval, applied to its file, and says so when it moved on meanwhile" do
      open = request("add_inbound", name: "https", ports: "443", protocol: "TCP", from: "network", source: "public").submit!(actor: operator)
      open.update!(state: "waiting_for_approval", pr_number: 71, head_sha: "b" * 40)
      form = request("note", id: files_of(open)["grants"].sole["id"], reason: "tunnel")
      expect(form).to have_attributes(joining?: true, refusal: nil, submit_label: "Add to change ##{open.id}")
      expect(form.base).to eq(files_of(open))
      expect(form.submit!(actor: operator)).to eq(open)
      expect(open.reload).to have_attributes(state: "proposing", title: "Allow network public on 443/tcp into fleet; edit a note on fleet's access")
      expect(files_of(open)["grants"].sole["reason"]).to eq("tunnel")
      expect(Run.where(job_type: "propose").last.parameters).to include("change_request" => open.id)

      open.update!(state: "waiting_for_approval", title: "x" * 110)
      allow_any_instance_of(ChangeRequest).to receive(:lock!) { |change| change.update_columns(state: "applying", approved_plan_hash: "p" * 64) }
      late = request("remove_inbound", name: "https")
      expect(late.submit!(actor: operator)).to be_nil
      expect(late.errors.full_messages).to eq([ "Change ##{open.id} moved on just now: try again." ])
    end

    it "joins a change that deletes the file, starting from nothing" do
      open = request("remove_inbound", name: "postgres").submit!(actor: operator)
      expect(open.files).to eq([ { "delete" => "tf-config/projects/network/access_fleet.tf" } ])
      open.update!(state: "waiting_for_approval", pr_number: 71, head_sha: "b" * 40, title: "x" * 100)
      form = request("add_inbound", name: "web", ports: "80", protocol: "TCP", from: "network", source: "public")
      expect(form.base).to include("network" => "protected", "exposures" => {}, "grants" => [])
      expect(form.submit!(actor: operator).title).to eq("Change fleet's access") # too long to name both
    end
  end

  it "asks for the network of an instance from before the console, and takes port ranges with a dash" do
    form = request("expose", name: "web", ports: "8000-8010", protocol: "TCP")
    expect(form.network_known?).to be(false)
    expect(form.submit!(actor: operator)).to be_nil
    expect(form.errors.full_messages).to eq([ "Choose the network fleet is on: its file doesn't say" ])
    change = request("expose", name: "web", ports: "8000-8010", protocol: "TCP", network: "public").submit!(actor: operator)
    expect(change.files.first["access"]["state"]).to include("network" => "public", "exposures" => { "web" => { "ports" => [ "8000:8010" ], "protocol" => "TCP" } })
  end

  it "grants from an instance, a network or the internet, and asks to confirm a grant OPNsense can't enforce" do
    merged(base)
    generated(ci, "private")
    change = request("grant", exposure: "postgres", from: "instance", source: "ci", reason: "CI runs migrations").submit!(actor: operator)
    grant = change.files.first["access"]["state"]["grants"].sole
    expect(grant).to include("exposure" => "postgres", "from" => "instance", "source" => "ci", "source_host" => "ci-vm.hostilecity.net", "source_network" => "private", "reason" => "CI runs migrations")
    expect(change.title).to eq("Grant postgres on fleet to instance ci")
    change.update!(state: "rejected")

    same = request("grant", exposure: "postgres", from: "network", source: "protected")
    expect(same.submit!(actor: operator)).to be_nil
    expect(same.errors.full_messages.sole).to start_with("The source is on fleet's own network")
    expect(request("grant", exposure: "postgres", from: "network", source: "protected", confirm_same_network: "1").submit!(actor: operator).title)
      .to eq("Grant postgres on fleet to network protected")
    ChangeRequest.last.update!(state: "rejected")

    expect(request("grant", exposure: "postgres", from: "internet", wan_port: "8443").submit!(actor: operator).title).to eq("Grant postgres on fleet to the internet")
    held = Instance.create!(tenant: "legacy/fleet", name: "web", address: "module.web", in_git: true, in_state: true, dns_name: "web-vm.hostilecity.net")
    expect(described_class.new(instance: held, operation: "expose", params: { name: "x", ports: "1", protocol: "TCP", network: "public" })).to be_valid
    expect(ChangeRequest.access_states["fleet"].last["grants"].last["wan_port"]).to eq(8443) # the open change counts
    ChangeRequest.last.update!(state: "rejected")
    merged(base.merge("grants" => [ { "id" => "g000003", "exposure" => "postgres", "from" => "internet", "wan_port" => 8443 } ]))
    expect(request("grant", exposure: "postgres", from: "internet", wan_port: "8443").tap(&:validate).errors.full_messages)
      .to eq([ "WAN port 8443 is forwarded to fleet already: two forwards of one port conflict" ])
    other = ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "applied", merge_sha: "e" * 40, merged_at: Time.current,
                                  files: [ { "access" => { "name" => "web", "state" => base.merge("host" => "web-vm.hostilecity.net", "grants" => [ { "id" => "g000004", "exposure" => "postgres", "from" => "internet", "wan_port" => 9000 } ]) } } ],
                                  **ChangeRequest.requested_by(operator))
    expect(other).to be_persisted
    expect(request("grant", exposure: "postgres", from: "internet", wan_port: "9000").tap(&:validate).errors.full_messages)
      .to eq([ "WAN port 9000 is forwarded to web already: two forwards of one port conflict" ])
    merged(base)
    expect(request("grant", exposure: "postgres", from: "internet", wan_port: "port").tap(&:validate).errors.full_messages).to eq([ "The WAN port must be a number" ])
    expect(request("grant", exposure: "postgres", from: "instance", source: "ghost").tap(&:validate).errors.full_messages).to eq([ "Ghost isn't an instance a grant can come from" ])
  end

  it "needs a source instance's network, from its file, its access file or the form" do
    merged(base)
    form = request("grant", exposure: "postgres", from: "instance", source: "ci")
    expect(form.tap(&:validate).errors.full_messages).to eq([ "The console doesn't know ci's network: choose it as the source's network" ])
    expect(request("grant", exposure: "postgres", from: "instance", source: "ci", source_network: "private")).to be_valid
  end

  it "revokes, stops exposing (with its grants), allows and stops egress, and deletes a file left empty" do
    merged(base.merge("grants" => [ { "id" => "g000001", "exposure" => "postgres", "from" => "network", "source" => "public" } ],
                      "egress" => [ { "id" => "e000001", "alias" => "fastly_public", "ports" => "443", "protocol" => "TCP" } ]))
    revoke = request("revoke", id: "g000001").submit!(actor: operator)
    expect(revoke.files.first["access"]["state"]["grants"]).to eq([])
    revoke.update!(state: "rejected")
    expect(request("revoke", id: "g999999").tap(&:validate).errors.full_messages).to eq([ "That grant isn't on main" ])

    expect(request("egress", alias: "github_meta", ports: "443", protocol: "TCP").tap(&:validate).errors.full_messages)
      .to eq([ "Github_meta isn't an alias OPNsense listed at the last sync: make it in OPNsense, then Sync now" ])
    OpnsenseAlias.create!(name: "github_meta", alias_type: "urljson", seen_at: Time.current)
    egress = request("egress", alias: "github_meta", ports: "443", protocol: "TCP", reason: "runner").submit!(actor: operator)
    expect(egress.files.first["access"]["state"]["egress"].map { _1["alias"] }).to eq(%w[fastly_public github_meta])
    expect(egress.title).to eq("Allow fleet egress to github_meta")
    egress.update!(state: "rejected")

    unegress = request("unegress", id: "e000001").submit!(actor: operator)
    expect(unegress.title).to eq("Stop fleet's egress to an alias")
    unegress.update!(state: "rejected")
    expect(request("unegress", id: "e999999").tap(&:validate).errors.full_messages).to eq([ "That egress grant isn't on main" ])

    merged(base)
    gone = request("unexpose", name: "postgres").submit!(actor: operator)
    expect(gone).to have_attributes(files: [ { "delete" => "tf-config/projects/network/access_fleet.tf" } ], title: "Stop exposing postgres on fleet")
  end

  it "refuses an unknown operation, a second exposure of a name, a change of nothing, and an instance without DNS" do
    merged(base)
    expect(request("explode").tap(&:validate).errors.full_messages).to eq([ "Choose what to change." ])
    expect(request("expose", name: "postgres", ports: "5432", protocol: "TCP").tap(&:validate).errors.full_messages).to eq([ "Postgres is exposed already" ])
    expect(request("unexpose", name: "web").tap(&:validate).errors.full_messages).to eq([ "Web isn't exposed" ])
    allow(Generated::AccessFile).to receive(:new).and_wrap_original { |original, **kwargs| original.call(**kwargs.merge(state: base)) }
    expect(request("expose", name: "x", ports: "1", protocol: "TCP").tap(&:validate).errors.full_messages).to eq([ "That changes nothing." ])
    fleet.update!(dns_name: nil)
    expect(request("expose").refusal).to eq("fleet has no DNS record yet: change its access once main is applied.")
  end

  it "refuses a retire while an access change is open, and flags a grant from a retired instance" do
    open = ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "waiting_for_approval",
                                 files: [ { "access" => { "name" => "fleet", "state" => base } } ], **ChangeRequest.requested_by(operator))
    fleet.update!(address: "module.fleet")
    allow(ChangeRequest).to receive(:generated_values).and_return({ "name" => "fleet" })
    expect(RetireRequest.new(instance: fleet).refusal).to eq("fleet's access has a change waiting (##{open.id}): finish it first, so its rules go with it.")
    form = request("expose")
    expect(form.gone_source?({ "from" => "instance", "source" => "ghost" })).to be(true)
    expect(form.gone_source?({ "from" => "instance", "source" => "ci" })).to be(false)
    expect(form.gone_source?({ "from" => "network", "source" => "public" })).to be(false)
  end

  it "opens the access file's removal beside a retire" do
    merged(base)
    retire = RetireRequest.new(instance: fleet)
    allow(retire).to receive(:valid?).and_return(true)
    allow(retire).to receive(:reset_checks)
    fleet.update!(address: "module.fleet")
    expect { retire.submit!(actor: operator) }.to change { ChangeRequest.where(kind: "access").count }.by(1)
    expect(ChangeRequest.where(kind: "access").last).to have_attributes(files: [ { "delete" => "tf-config/projects/network/access_fleet.tf" } ], title: "Remove fleet's access (retired)")
  end

  describe "with tenants (ACCESS-SEGMENTS, ADR 0021 section 3)" do
    let!(:fleet_tenant) { new_tenant!("fleet", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", state: "ready", interface_identifier: "opt9") }
    let!(:shadetree_tenant) { new_tenant!("shadetree", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt10") }
    let(:web) { Instance.create!(tenant: "legacy/shadetree", name: "web", address: "module.web", in_git: true, in_state: true, dns_name: "web-vm.hostilecity.net") }

    before { generated(fleet, "tenant") } # fleet is in its tenant

    it "writes a VM in its tenant as the tenant's, and takes grants from a tenant, a legacy /24, a legacy VM or the internet by posture" do
      form = request("expose", name: "postgres", ports: "5432", protocol: "TCP")
      expect(form).to have_attributes(in_tenant?: true, instance_network: "tenant", accepted_sources: %w[tenant network instance internet])
      change = form.submit!(actor: operator)
      expect(form.errors.full_messages).to eq([])
      expect(change.files.first.dig("access", "state")).to include("network" => "tenant", "tenant" => "fleet")
      merged(change.files.first.dig("access", "state"))
      change.update!(state: "applied")

      grant = request("grant", exposure: "postgres", from: "tenant", source: "shadetree").submit!(actor: operator)
      expect(grant.title).to eq("Grant postgres on fleet to tenant shadetree")
      expect(grant.files.first.dig("access", "state", "grants").sole).to include("from" => "tenant", "source" => "shadetree")
      grant.update!(state: "rejected")

      own = request("grant", exposure: "postgres", from: "tenant", source: "fleet")
      expect(own.submit!(actor: operator)).to be_nil
      expect(own.errors.full_messages.sole).to eq("Already allowed inside this tenant: fleet and tenant fleet's other VMs reach each other freely, so no rule is needed")
      shadetree_tenant.update!(state: "creating")
      creating = request("grant", exposure: "postgres", from: "tenant", source: "shadetree")
      expect(creating.submit!(actor: operator)).to be_nil
      expect(creating.errors.full_messages.sole).to eq("Shadetree isn't a ready tenant")
      shadetree_tenant.update!(state: "ready")

      generated(web, "tenant")
      moved = request("grant", exposure: "postgres", from: "instance", source: "web")
      expect(moved.submit!(actor: operator)).to be_nil
      expect(moved.errors.full_messages.sole).to start_with("Web is in tenant shadetree: grant from tenant shadetree")
      expect(moved.source_instances.map(&:name)).to eq([ "ci" ]) # only VMs still on a legacy /24
      expect(request("grant", exposure: "postgres", from: "network", source: "protected").submit!(actor: operator).title).to eq("Grant postgres on fleet to network protected")
    end

    it "keeps a protected tenant from the internet, and a private one from everything but protected tenants (ADR 0024)" do
      fleet_tenant.update!(posture: "protected")
      merged(base.merge("network" => "tenant", "tenant" => "fleet"))
      internet = request("grant", exposure: "postgres", from: "internet", wan_port: "8443")
      expect(internet.submit!(actor: operator)).to be_nil
      expect(internet.errors.full_messages.sole).to eq("Fleet is in a protected tenant, which takes no grants from the internet")
      expect(request("grant", exposure: "postgres", from: "elsewhere").tap { _1.submit!(actor: operator) }.errors.full_messages.sole).to eq("Elsewhere isn't a source fleet's protected tenant takes")
      fleet_tenant.update!(posture: "private")
      network = request("grant", exposure: "postgres", from: "network", source: "public")
      expect(network.accepted_sources).to eq(%w[tenant])
      expect(network.submit!(actor: operator)).to be_nil
      expect(network.errors.full_messages.sole).to eq("Fleet is in a private tenant, which takes grants only from protected tenants")
      new_tenant!("lb", posture: "public", vlan_id: 2802, subnet: "10.28.192.16/28", state: "ready", interface_identifier: "opt11")
      public_source = request("grant", exposure: "postgres", from: "tenant", source: "lb")
      expect(public_source.submit!(actor: operator)).to be_nil
      expect(public_source.errors.full_messages.sole).to eq("Fleet is in a private tenant, which takes grants only from protected tenants")
      change = request("grant", exposure: "postgres", from: "tenant", source: "shadetree").submit!(actor: operator)
      expect(change.files.first.dig("access", "state", "grants").sole).to include("from" => "tenant", "source" => "shadetree")
    end

    it "makes egress the tenant's, refusing one another VM of the tenant already holds" do
      generated(web, "tenant")
      web.update!(tenant: "legacy/fleet")
      ChangeRequest.where(target_path: "tf-config/projects/shadetree/instance_web.tf").update_all(root: "legacy/fleet", target_path: "tf-config/projects/fleet/instance_web.tf")
      ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "applied", merge_sha: "c" * 40, merged_at: Time.current, **ChangeRequest.requested_by(operator),
                            files: [ { "access" => { "name" => "web", "state" => { "network" => "tenant", "tenant" => "fleet", "host" => "web-vm.hostilecity.net", "exposures" => {}, "grants" => [],
                                                                                    "egress" => [ { "id" => "e000001", "alias" => "smtp_relay", "ports" => "587", "protocol" => "TCP" } ] } } } ])
      OpnsenseAlias.record!([ { "name" => "smtp_relay", "type" => "host" }, { "name" => "fastly", "type" => "network" } ])
      form = request("egress", alias: "smtp_relay", ports: "587", protocol: "TCP")
      expect(form.tenant_egress.map { [ _1.first.name, _1.last ] }).to eq([ [ "web", { "id" => "e000001", "alias" => "smtp_relay", "ports" => "587", "protocol" => "TCP" } ] ])
      expect(form.submit!(actor: operator)).to be_nil
      expect(form.errors.full_messages.sole).to eq("Tenant fleet already reaches smtp_relay on 587/tcp, through web's grant")
      expect(request("egress", alias: "fastly", ports: "443", protocol: "TCP").submit!(actor: operator).files.first.dig("access", "state", "egress").sole).to include("alias" => "fastly")
      # fleet's open change holds fastly now: web, in the same tenant, can't add it again (review of #230)
      on_web = described_class.new(instance: web, operation: "egress", params: { alias: "fastly", ports: "443", protocol: "TCP" })
      expect(on_web.submit!(actor: operator)).to be_nil
      expect(on_web.errors.full_messages.sole).to eq("Tenant fleet already reaches fastly on 443/tcp, through fleet's grant")

      legacy = Instance.create!(tenant: "legacy/platform", name: "lb", address: "module.lb", in_git: true, in_state: true, dns_name: "lb-vm.hostilecity.net")
      expect(described_class.new(instance: legacy).tenant_egress).to eq([])
    end

    it "flags a grant from its own tenant as needless, and names a source the tenant doesn't take" do
      merged(base.merge("network" => "tenant", "tenant" => "fleet", "grants" => [ { "id" => "g000001", "exposure" => "postgres", "from" => "tenant", "source" => "fleet" } ]))
      form = request("grant", exposure: "postgres", from: "bogus")
      expect(form.own_tenant_grant?(form.grants.sole)).to be(true)
      expect(form.own_tenant_grant?({ "from" => "tenant", "source" => "shadetree" })).to be(false)
      expect(form.submit!(actor: operator)).to be_nil
      expect(form.errors.full_messages.sole).to eq("Bogus isn't a source fleet's public tenant takes")
      fleet_tenant.destroy!
      expect(request("expose").accepted_sources).to be_nil # no tenant row: no posture to read
    end
  end

  it "refuses a change while the instance is moving into its tenant, and a grant from an instance that is (review of ACCESS-SEGMENTS part 3)" do
    generated(fleet, "protected")
    generated(ci, "public")
    # TENANT-MOVE: a move out of its root, into another tenant's (validations aside: only its root, source and file count here).
    moving_out = lambda do |vm, from|
      ChangeRequest.new(root: "legacy/shadetree", source_root: from, title: "Move #{vm.name}", kind: "move", state: "waiting_for_approval", files: [ { "write" => {} } ],
                        target_path: "tf-config/projects/shadetree/instance_#{vm.name}.tf", **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) }
    end
    move = moving_out.(fleet, "legacy/fleet")
    expect(request("expose", name: "postgres", ports: "5432", protocol: "TCP").refusal).to eq("Change ##{move.id} moves fleet into tenant shadetree (Legacy): change its access once it's applied.")
    move.update_columns(state: "rejected")
    moving = moving_out.(ci, ci.tenant)
    merged(base)
    form = request("grant", exposure: "postgres", from: "instance", source: "ci")
    expect(form.submit!(actor: operator)).to be_nil
    expect(form.errors[:base]).to eq([ "Ci is moving into tenant shadetree (Legacy) (change ##{moving.id}), which leaves its address: grant from it once it's applied" ])
  end
end
