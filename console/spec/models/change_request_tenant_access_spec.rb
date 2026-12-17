require "rails_helper"

# The changes of a tenant's access file (ACCESS-PORTS): an access change writes or deletes it, and a migration writes it
# and deletes its VMs' own files, nothing else.
RSpec.describe ChangeRequest do
  let(:operator) { create(:operator) }
  let(:state) { { "tenant" => "shadetree", "vms" => {}, "rules" => [], "egress" => [ { "id" => "e000001", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP" } ] } }
  let(:write) { { "tenant_access" => { "tenant" => "shadetree", "state" => state } } }

  before { new_tenant!("shadetree") }

  def change(kind, files) = described_class.new(root: "network", title: "x", kind:, files:, **described_class.requested_by(operator))

  it "takes a tenant's file, or its deletion, in an access change, and its write then the VMs' deletions in a migration" do
    expect(change("access", [ write ])).to be_valid
    expect(change("access", [ write ]).tap(&:valid?).target_path).to eq("tf-config/projects/network/access_tenant_shadetree.tf")
    expect(change("access", [ { "delete" => "tf-config/projects/network/access_tenant_shadetree.tf" } ])).to be_valid
    expect(change("access_migrate", [ write, { "delete" => "tf-config/projects/network/access_stg-shadetree.tf" } ])).to be_valid
    expect(change("access_migrate", [ write ]).tap(&:valid?).errors[:files]).to eq([ "must write a tenant's access file, then delete its instances' access files, for a migration" ])
    expect(change("access_migrate", [ { "delete" => "tf-config/projects/network/access_stg-shadetree.tf" }, write ]).tap(&:valid?).errors[:files])
      .to eq([ "must write a tenant's access file, then delete its instances' access files, for a migration" ])
    expect(change("access_migrate", [ write, { "delete" => "tf-config/projects/network/access_tenant_fleet.tf" } ]).tap(&:valid?).errors[:files]).to eq([ "can delete only instances' access files in a migration" ])
    expect(change("access", [ { "delete" => "tf-config/projects/network/main.tf" } ]).tap(&:valid?).errors[:files]).to eq([ "can delete only access files" ])
    expect(change("access_migrate", [ write ]).root).to eq("network")
    expect(described_class::NETWORK_KINDS).to include("access_migrate")
  end

  it "writes a tenant's file only through the generated header, like every generated file" do
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "tf-config/projects/network"))
      writer = Generated::Writer.new(dir)
      file = Generated::TenantAccessFile.new(tenant: "shadetree", state:)
      expect(writer.write(file)).to eq(:created)
      expect(writer.write(file)).to eq(:unchanged)
      expect(writer.delete(file.path)).to eq(:deleted)
    end
  end
end
