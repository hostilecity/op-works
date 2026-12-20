require "rails_helper"

# A retired instance's volumes file (VOLUME-DISKS part 2, ADR 0017): each kept volume's vsphere_virtual_disk, as its
# instance file declared it.
RSpec.describe Generated::VolumesFile do
  def kept(**overrides) = described_class.new(tenant: "legacy/fleet", name: "web-old", volumes: [ { "name" => "data", "size_gb" => 50, "path" => "volumes/web-old/data.vmdk" },
                                                                                                  { name: "data", size_gb: 5, path: "volumes/web/data.vmdk" } ], **overrides)

  it "declares each volume in its instance file's form, in path order, under the header" do
    file = kept
    expect(file.path).to eq("tf-config/projects/fleet/volumes_web-old.tf")
    expect(file.declarations).to eq([ [ "resource", %(vsphere_virtual_disk" "web-old_data) ], [ "resource", %(vsphere_virtual_disk" "web_data) ] ])
    expect(Generated::Header.state(file.content)).to eq(:intact)
    expect(file.body).to eq([ { "name" => "data", "size_gb" => 50, "path" => "volumes/web-old/data.vmdk" }, { "name" => "data", "size_gb" => 5, "path" => "volumes/web/data.vmdk" } ]
                              .map { Generated::InstanceFile.volume_block(_1) }.join("\n"))
    expect(described_class::PATH.match("tf-config/tenants/web/volumes_web-old.tf")[:name]).to eq("web-old")
  end

  it "refuses what isn't a root, a name, or volumes" do
    expect { kept(tenant: "elsewhere") }.to raise_error(ArgumentError, /unknown tenant/)
    expect { kept(name: "Web") }.to raise_error(ArgumentError, /lowercase DNS label/)
    expect { kept(volumes: []) }.to raise_error(ArgumentError, "a volumes file holds at least one volume")
    expect { kept(volumes: [ "data" ]) }.to raise_error(ArgumentError, "a volume is a hash of name, size_gb and path")
    expect { kept(volumes: [ { "name" => "data", "size_gb" => 0, "path" => "volumes/web/data.vmdk" } ]) }.to raise_error(ArgumentError, /whole number of GB/)
    same = { "name" => "data", "size_gb" => 1, "path" => "volumes/web/data.vmdk" }
    expect { kept(volumes: [ same, same ]) }.to raise_error(ArgumentError, "two volumes share a path")
  end
end
