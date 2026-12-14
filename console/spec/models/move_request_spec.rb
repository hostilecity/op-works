require "rails_helper"

# Move to tenant (ACCESS-SEGMENTS, ADR 0021 section 4; mockup instance-v2-settings.html).
RSpec.describe MoveRequest do
  let(:operator) { create(:operator) }
  # Converted to the generated form by hand: its values come from main, as the last plan found them.
  let(:converted) do
    { "name" => "sandbox", "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "Hard disk 1", "fleet_agent" => true }
  end
  let(:sandbox) do
    Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, ipv4: "10.27.0.22", network: "public", file_values: converted,
                     observed_at: Time.current)
  end
  let(:values) do
    { "name" => "stg", "network" => "protected", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "fleet_agent" => false,
      "image_ovf" => "/rails/storage/images/d.ova" }
  end

  # The mapped tenant fleet, and a VM of legacy fleet already on its port group, so legacy fleet's root keeps the lookup.
  def tenant(state: "ready", kept: true)
    new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state:, interface_identifier: "opt9", root_written: true).tap { mapped_vm! if kept }
  end

  def merged(files, kind:, root: "legacy/fleet")
    ChangeRequest.create!(root:, title: "x", kind:, state: "applied", merge_sha: "d" * 40, merged_at: Time.current, files:, **ChangeRequest.requested_by(operator))
  end

  def access(name, state) = merged([ { "access" => { "name" => name, "state" => state } } ], kind: "access", root: Tenants::Roots::NETWORK)

  def access_state(grants: [], egress: [])
    { "network" => "public", "host" => "x-vm.hostilecity.net", "exposures" => { "web" => { "ports" => [ "443" ], "protocol" => "TCP" } }, "grants" => grants, "egress" => egress }
  end

  def from_sandbox(id) = { "id" => id, "exposure" => "web", "from" => "instance", "source" => "sandbox", "source_host" => "sandbox-vm.hostilecity.net", "source_network" => "public" }

  it "says why a VM can't move, in the order the owner can act on" do
    expect(described_class.new(instance: sandbox).refusal).to eq("sandbox moves out of fleet (Legacy) into a new tenant with TENANT-MOVE: no new tenant holds this legacy tenant's VMs yet.")
    t = tenant(state: "creating", kept: false)
    # TENANT-CREATE's hand edit: legacy fleet's root looks up no tenant's port group unless a VM of its is on one already.
    expect(described_class.new(instance: sandbox).refusal).to eq("fleet (Legacy)'s root no longer looks up tenant fleet's port group (TENANT-CREATE's hand edit), so sandbox moves into a new tenant with TENANT-MOVE.")
    mapped_vm!
    expect(described_class.new(instance: sandbox).refusal).to eq("Tenant fleet isn't ready yet (creating): move sandbox once it is.")
    t.update!(state: "ready", root_written: false)
    expect(described_class.new(instance: sandbox).refusal).to eq("Tenant fleet's VM root isn't written yet: no VM moves into it until it is.")
    t.update!(root_written: true)
    unborn = Instance.create!(tenant: "legacy/fleet", name: "unborn", address: "module.unborn", in_git: true, in_state: false)
    expect(described_class.new(instance: unborn).refusal).to eq("unborn isn't created yet: it moves once main is applied.")
    console = Instance.create!(tenant: "legacy/fleet", name: "console", address: "module.console", in_git: true, in_state: true)
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:console_vm).and_return({ tenant: "legacy/fleet", name: "console" })
    expect(described_class.new(instance: console)).to have_attributes(console_vm?: true, refusal: include("runs the console's worker", "by hand, last, with the runbook"))
    hand = Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, network: "public")
    expect(described_class.new(instance: hand).refusal).to eq("tf-config/projects/fleet/instance_fleet.tf is hand-written: convert it to the generated form first, in a pull request " \
                                                              "whose plan shows no changes, then move fleet here.")
    old = Instance.create!(tenant: "legacy/fleet", name: "old", address: "module.old", in_git: true, in_state: true, network: "public",
                           file_values: converted.merge("name" => "old").except("disk_label"), observed_at: Time.current) # values from before VM-ONE-SHAPE
    expect(described_class.new(instance: old).refusal).to eq("Its disk label isn't known yet: refresh, then move old.")
    expect(described_class.new(instance: sandbox).refusal).to be_nil
    allow_any_instance_of(Tenant).to receive(:vm_count).and_return(13)
    expect(described_class.new(instance: sandbox).refusal).to eq("Tenant fleet is full: its /28 has room for 13 VMs.")
  end

  it "refuses a VM that grants from it would stop matching once it moves, and one whose access is changing; its own egress follows it (part 4)" do
    tenant
    access("sandbox", access_state(egress: [ { "id" => "e000001", "alias" => "fastly", "ports" => "443", "protocol" => "TCP" } ]))
    expect(described_class.new(instance: sandbox).refusal).to be_nil # AccessRequest.follow_move! writes it as the tenant's after the move
    access("db", access_state(grants: [ from_sandbox("g000001") ]))
    access("web", access_state(grants: [ from_sandbox("g000002"), { "id" => "g000003", "exposure" => "web", "from" => "internet", "wan_port" => 8443 } ]))
    expect(described_class.new(instance: sandbox).refusal).to eq("sandbox is the source of grants on db and web, rules that match its legacy address and would stop once it moves: " \
                                                                 "grant from tenant fleet on each, revoke these, then move it.")
    access("db", access_state)
    access("web", access_state)
    expect(described_class.new(instance: sandbox).refusal).to be_nil
    open = ChangeRequest.propose!(root: Tenants::Roots::NETWORK, title: "x", kind: "access", actor: operator, files: [ { "access" => { "name" => "sandbox", "state" => access_state } } ])
    expect(described_class.new(instance: sandbox).refusal).to eq("sandbox's access has a change waiting (##{open.id}): finish it first.")
  end

  it "writes a converted file again with the tenant's port group, and refuses a second move while one is open" do
    tenant
    change = described_class.new(instance: sandbox).submit!(actor: operator)
    expect(change).to have_attributes(kind: "move", root: "legacy/fleet", files: [ { "write" => converted.merge("network" => "tenant") } ], target_path: "tf-config/projects/fleet/instance_sandbox.tf")
    expect(change.file_operations.sole.last.content).to include(%(source = "../../modules/vm"\n), %(disk_label  = "Hard disk 1"), "network_id  = module.placement.tenant_network_id")
    expect(AuditEvent.find_by!(action: Audit::Actions::CHANGE_PROPOSED).changeset).to include("from" => "10.27.0.22", "tenant" => "10.27.192.0/28")
    again = described_class.new(instance: sandbox)
    expect(again.submit!(actor: operator)).to be_nil
    expect(again.errors[:base]).to eq([ "sandbox already has a change waiting (##{change.id}): finish it first." ])
    expect(Tenant.find_by!(key: "fleet").vm_count).to eq(2) # the move on its way takes an address, beside kept
    expect(Tenant.placed?(sandbox)).to be(false) # not merged yet
    change.update!(state: "failed", merge_sha: "e" * 40, merged_at: 1.second.from_now) # merged, its apply stopped part way: on main, and still pending
    expect(Tenant.placed?(sandbox)).to be(true)
    expect(Tenant.find_by!(key: "fleet").vm_count).to eq(2) # counted once (review of part 3)
    sandbox.update!(network: "tenant")
    change.update!(state: "applied")
    expect(Tenant.find_by!(key: "fleet").vm_count).to eq(2)
  end

  it "writes a file the console generated again with the tenant's port group, keeping its values" do
    tenant
    stg = Instance.create!(tenant: "legacy/fleet", name: "stg", address: "module.stg", in_git: true, in_state: true)
    merged([ { "write" => values } ], kind: "request")
    expect(Tenant.placed?(stg)).to be(false)
    change = described_class.new(instance: stg).submit!(actor: operator)
    expect(change.files).to eq([ { "write" => values.merge("network" => "tenant") } ])
    expect(change.file_operations.sole.last.content).to include("network_id  = module.placement.tenant_network_id")
    expect(ChangeRequest.new(root: "legacy/fleet", title: "x", kind: "move", files: [ { "write" => values } ]).tap(&:validate).errors[:files])
      .to eq([ "must put the VM on its tenant's port group for a move" ])
    expect(ChangeRequest.new(root: "legacy/fleet", title: "x", kind: "move", files: [ { "delete" => "tf-config/projects/fleet/instance_stg.tf" } ]).tap(&:validate).errors[:files])
      .to eq([ "must be one instance file for a move" ])
  end

  it "reads a VM's place from main's file, and its values from history first, main after a retire only once a plan has seen the file again" do
    hand = Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, network: "tenant")
    expect(Tenant.placed?(hand)).to be(true) # moved by hand: main's file names the tenant's port group
    expect(ChangeRequest.generated_values(sandbox)).to eq(converted)
    retire = merged([ { "delete" => "tf-config/projects/fleet/instance_sandbox.tf" } ], kind: "retire")
    retire.update_columns(target_path: "tf-config/projects/fleet/instance_sandbox.tf", merged_at: 1.minute.from_now)
    expect(ChangeRequest.generated_values(sandbox)).to be_nil
    sandbox.update!(observed_at: 2.minutes.from_now)
    expect(ChangeRequest.generated_values(sandbox)).to eq(converted)
  end

  it "names what reaches the VM on its legacy /24 without OPNsense today: grants from that network, and the VMs still on it (review of #229)" do
    tenant
    expect(described_class.new(instance: Instance.create!(tenant: "legacy/fleet", name: "unread", address: "module.unread", in_git: true, in_state: true)).same_network).to eq([ [], [] ])
    expect(described_class.new(instance: sandbox).same_network).to eq([ [], [] ])
    Instance.create!(tenant: "legacy/shadetree", name: "web", address: "module.web", in_git: true, in_state: true, network: "public")
    Instance.create!(tenant: "legacy/fleet", name: "moved", address: "module.moved", in_git: true, in_state: true, network: "tenant")
    Instance.create!(tenant: "legacy/platform", name: "lb", address: "module.lb", in_git: true, in_state: true, network: "protected")
    access("sandbox", access_state(grants: [ { "id" => "g000004", "exposure" => "web", "from" => "network", "source" => "public" },
                                             { "id" => "g000005", "exposure" => "web", "from" => "network", "source" => "protected" } ]))
    move = described_class.new(instance: sandbox)
    expect(move).to have_attributes(legacy_network: "public", same_network: [ [ "web" ], [ "web" ] ])
    expect(move.refusal).to be_nil # a warning only
  end

  it "refuses a VM holding grants its tenant's posture refuses, naming them, and says what egress follows it (review of #230)" do
    t = tenant
    access("sandbox", access_state(grants: [ { "id" => "g000006", "exposure" => "web", "from" => "internet", "wan_port" => 8443 },
                                             { "id" => "g000007", "exposure" => "web", "from" => "network", "source" => "protected" } ],
                                   egress: [ { "id" => "e000001", "alias" => "fastly", "ports" => "443", "protocol" => "TCP" } ]))
    expect(described_class.new(instance: sandbox).refusal).to eq("Tenant fleet is protected, which takes no grants from the internet: revoke web from the internet on the Access tab first.")
    t.update!(posture: "private")
    expect(described_class.new(instance: sandbox).refusal).to eq("Tenant fleet is private, which takes no grants: revoke web from the internet and web from network protected on the Access tab first.")
    t.update!(posture: "public")
    expect(described_class.new(instance: sandbox)).to have_attributes(refusal: nil, egress: [ include("alias" => "fastly") ])
  end
end
