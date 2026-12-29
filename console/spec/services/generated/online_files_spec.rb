require "rails_helper"

# The two files that Infra CI puts online with terraform test (ONLINE-ONE-CHANGE, tf-config/test-online/example): as the console writes them.
RSpec.describe "The files of an app that goes online" do
  folder = Rails.root.join("../tf-config/test-online/example")

  it "are what the generators write" do
    new_tenant!("shop", root_written: true)
    tunnel = Generated::TunnelFile.new(tenant: "shop", name: "edge", tunnel_name: "edge", account_id: "0123456789abcdef" * 2, dns_zone: "example.net", routes: [ "shop.example.org" ], zones: { "shop.example.org" => { "name" => "example.org", "id" => "a" * 32 } })
    sign_in = Generated::AccessControlFile.new(tenant: "shop", name: "web", hostnames: [ { "hostname" => "shop.example.org", "allow" => "owner-only", "session" => "24h", "bypass" => [] } ])
    { "instance_edge.tunnel.tf" => tunnel, "access_control_web.tf" => sign_in }.each do |name, file|
      expect(folder.join(name).read).to eq(file.content), "render it again: File.write(folder.join(name), file.content)"
    end
  end
end
