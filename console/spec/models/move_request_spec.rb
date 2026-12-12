require "rails_helper"

# Move to tenant (ACCESS-SEGMENTS, ADR 0021 section 4; mockup instance-v2-settings.html).
RSpec.describe MoveRequest do
  let(:operator) { create(:operator) }
  let(:sandbox) { Instance.create!(project: "fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, ipv4: "10.27.0.22") }
  let(:values) do
    { "name" => "stg", "network" => "protected", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "fleet_agent" => false,
      "image_ovf" => "/rails/storage/images/d.ova" }
  end

  def tenant(state: "ready") = Tenant.create!(project: "fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state:, interface_identifier: "opt9")

  def merged(files, kind:, path_project: "fleet")
    ChangeRequest.create!(project: path_project, title: "x", kind:, state: "applied", merge_sha: "d" * 40, merged_at: Time.current, files:, **ChangeRequest.requested_by(operator))
  end

  it "says why a VM can't move, in the order the owner can act on" do
    expect(described_class.new(instance: sandbox).refusal).to eq("fleet has no tenant yet: create it on the project's page, then move sandbox here.")
    t = tenant(state: "creating")
    expect(described_class.new(instance: sandbox).refusal).to eq("fleet's tenant isn't ready yet (creating): move sandbox once it is.")
    t.update!(state: "ready")
    unborn = Instance.create!(project: "fleet", name: "unborn", address: "module.unborn", in_git: true, in_state: false)
    expect(described_class.new(instance: unborn).refusal).to eq("unborn isn't created yet: it moves once main is applied.")
    console = Instance.create!(project: "fleet", name: "console", address: "module.console", in_git: true, in_state: true)
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:console_vm).and_return({ project: "fleet", name: "console" })
    expect(described_class.new(instance: console).refusal).to include("runs the console's worker", "moves last, by hand with tf-config/bin/tf")
    expect(described_class.new(instance: sandbox).refusal).to be_nil
    allow_any_instance_of(Tenant).to receive(:vm_count).and_return(13)
    expect(described_class.new(instance: sandbox).refusal).to eq("fleet's tenant is full: its /28 has room for 13 VMs.")
  end

  it "proposes the override for a hand-written file, and refuses a second move while one is open" do
    tenant
    change = described_class.new(instance: sandbox).submit!(actor: operator)
    expect(change).to have_attributes(kind: "move", project: "fleet", files: [ { "move" => { "name" => "sandbox" } } ], target_path: "tf-config/projects/fleet/instance_sandbox_override.tf")
    expect(AuditEvent.find_by!(action: Audit::Actions::CHANGE_PROPOSED).changeset).to include("from" => "10.27.0.22", "tenant" => "10.27.192.0/28")
    again = described_class.new(instance: sandbox)
    expect(again.submit!(actor: operator)).to be_nil
    expect(again.errors[:base]).to eq([ "sandbox already has a change waiting (##{change.id}): finish it first." ])
    expect(Tenant.find_by!(project: "fleet").vm_count).to eq(1) # the move on its way takes an address
    expect(Tenant.placed?(sandbox)).to be(false) # not merged yet
    change.update!(state: "applied", merge_sha: "e" * 40, merged_at: Time.current)
    expect(Tenant.placed?(sandbox)).to be(true)
    expect(Tenant.find_by!(project: "fleet").vm_count).to eq(1)
  end

  it "writes a generated file again with the tenant's port group, keeping its values" do
    tenant
    stg = Instance.create!(project: "fleet", name: "stg", address: "module.stg", in_git: true, in_state: true)
    merged([ { "write" => values } ], kind: "request")
    expect(Tenant.placed?(stg)).to be(false)
    change = described_class.new(instance: stg).submit!(actor: operator)
    expect(change.files).to eq([ { "write" => values.merge("network" => "tenant") } ])
    expect(change.file_operations.sole.last.content).to include("network_id  = module.placement.tenant_network_id")
    expect(ChangeRequest.new(project: "fleet", title: "x", kind: "move", files: [ { "write" => values } ]).tap(&:validate).errors[:files])
      .to eq([ "must put the VM in its project's tenant for a move" ])
    expect(ChangeRequest.new(project: "fleet", title: "x", kind: "move", files: [ { "delete" => "tf-config/projects/fleet/instance_stg.tf" } ]).tap(&:validate).errors[:files])
      .to eq([ "must be one instance file, or one move override, for a move" ])
  end
end

RSpec.describe Generated::MoveFile do
  it "overrides only the module's network card, with the generated header, in a path the writer allows" do
    file = described_class.new(project: "fleet", name: "sandbox")
    expect(file).to have_attributes(path: "tf-config/projects/fleet/instance_sandbox_override.tf", declarations: [])
    expect(Generated::Header.state(file.content)).to eq(:intact)
    expect(file.body).to include(%(module "sandbox" {\n  network_id = module.placement.tenant_network_id\n}))
    expect { described_class.new(project: "network", name: "sandbox") }.to raise_error(ArgumentError, /unknown project/)
    expect { described_class.new(project: "fleet", name: "Bad_name") }.to raise_error(ArgumentError, /DNS label/)
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "tf-config/projects/fleet"))
      expect(Generated::Writer.new(dir).write(file)).to eq(:created)
      expect(Generated::Writer.new(dir).write(file)).to eq(:unchanged)
    end
  end
end
