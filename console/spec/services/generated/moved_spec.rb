require "rails_helper"

# A rename's moved blocks (INSTANCE-RENAME): written at a file's end, read back, and left out again.
RSpec.describe Generated::Moved do
  before { new_tenant!("shop", root_written: true) }

  def instance_file(**over) = Generated::InstanceFile.new(tenant: "shop", **rename_values("shop-1").symbolize_keys, **over)

  it "reads the name a file moves from, and gives the file without its block" do
    content = instance_file(moved_from: "web-1").content
    expect(described_class.from(content, "shop-1")).to eq("web-1")
    expect(described_class.from(content, "other")).to be_nil
    expect(described_class.from(instance_file.content, "shop-1")).to be_nil

    dropped = described_class.dropped("x.tf", content, %w[web-1])
    expect(dropped).to have_attributes(path: "x.tf", content: instance_file.content, declarations: [])
    expect(described_class.dropped("x.tf", content, %w[db-1])).to be_nil
    expect(described_class.dropped("x.tf", instance_file.content, %w[web-1])).to be_nil
    expect(described_class.dropped("x.tf", content.sub("4096", "8192"), %w[web-1])).to be_nil # edited by hand
  end

  it "takes only another instance's name" do
    [ "shop-1", "Web_1" ].each do |name|
      expect { instance_file(moved_from: name) }.to raise_error(ArgumentError, /moved_from/)
      expect { Generated::TunnelFile.new(tenant: "shop", name: "shop-1", tunnel_name: "edge", account_id: "a" * 32, dns_zone: "example.net", moved_from: name) }.to raise_error(ArgumentError, /moved_from/)
      expect { Generated::AccessControlFile.new(tenant: "shop", name: "shop-1", hostnames: [], moved_from: name) }.to raise_error(ArgumentError, /moved_from/)
    end
  end

  # Infra CI validates the same file with Terraform (tf-config/test-instance-file/renamed).
  it "keeps the example CI checks equal to what the console writes" do
    root = Rails.root.join("../tf-config/test-instance-file/renamed")
    values = rename_values("shop-1", dns_name: "store").symbolize_keys
    expect(root.join("instance_shop-1.tf").read).to eq(Generated::InstanceFile.new(tenant: "shop", **values, moved_from: "web-1").content)
  end
end
