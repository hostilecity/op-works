require "rails_helper"

# An instance's Cloudflare Access file (CLOUDFLARE-ACCESS-SERVICE, ADR 0025, FR-2.4): a call of modules/access_control
# naming its lists, never their addresses, with the header and checksum, in the shape terraform fmt leaves alone.
# tf-config/test-access-control/example/ is a new tenant's root with one, which Infra CI checks with fmt and validate.
RSpec.describe Generated::AccessControlFile do
  let(:hosts) do
    [ { "hostname" => "app.example.com", "allow" => "owner-only", "session" => "24h", "bypass" => [ "/webhooks/*", "/up" ] },
      { "hostname" => "admin.example.com", "allow" => "team", "session" => "30m", "bypass" => [] } ]
  end

  def file(hostnames = hosts, tenant: "example", name: "web") = described_class.new(tenant:, name:, hostnames:)

  it "renders the module call in the tenant's root, with lists by name and the worker's variables" do
    expect(file.path).to eq("tf-config/tenants/example/access_control_web.tf")
    expect(file.declarations).to eq([ [ "module", "access_control_web" ] ])
    expect(Generated::Header.state(file.content)).to eq(:intact)
    expect(file.body).to include(%(module "access_control_web" {), "  allow_lists = var.access_allow_lists", "  otp_idp_id  = var.access_otp_idp_id",
                                 %(    { hostname = "app.example.com", allow = "owner-only", session = "24h", bypass = ["/webhooks/*", "/up"] },))
    expect(file([]).body).to include("  hostnames   = []\n}")
    expect(file.body).not_to include("@")
    expect(described_class::PATH.match("tf-config/tenants/example/access_control_web.tf")[:name]).to eq("web")
    expect(described_class::PATH.match?("tf-config/projects/fleet/access_control_web.tf")).to be(false)
  end

  it "reads back the hostnames that it was given" do
    odd = [ hosts.first.merge("bypass" => [ "/a&b/'c'", "/x=1,(y)" ]), hosts.last ]
    [ hosts, odd, [] ].each { expect(described_class.read(file(_1).content)).to eq(_1) }
    expect(described_class.read(nil)).to be_nil
    by_hand = %(# hostname = "not.example.com"\n  hostnames = [{hostname="tight.example.com", allow = "team"},\n    {\n      "hostname" : "long.example.com"\n    }]\n)
    expect(described_class.read(by_hand)).to eq([ { "hostname" => "tight.example.com" }, { "hostname" => "long.example.com" } ])
  end

  it "matches the rendered copy Infra CI checks with terraform fmt and validate (tf-config/test-access-control/example)" do
    fixture = Rails.root.join("../tf-config/test-access-control/example")
    expect(fixture.join("access_control_web.tf").read).to eq(file.content)
    %w[backend.tf providers.tf variables.tf].each do |name|
      expect(fixture.join(name).read).to eq(Generated::TenantRoot::File.new(tenant: "example", file: name, bucket: "tf-state-example", access: name == "variables.tf").content), name
    end
    expect(Rails.root.join("../.github/actions/terraform/action.yml").read).to include("tf-config/test-access-control/*/")
  end

  it "renders variables.tf with Cloudflare Access's variables only when asked, the lists sensitive with no default" do
    plain = Generated::TenantRoot::File.new(tenant: "web", file: "variables.tf", bucket: "tf-state-example")
    access = Generated::TenantRoot::File.new(tenant: "web", file: "variables.tf", bucket: "tf-state-example", access: true)
    expect(plain.body).not_to include("access_allow_lists")
    expect(access.body).to start_with(plain.body)
    expect(access.body).to include(%(variable "access_allow_lists" {\n  description = "Each allow list's email addresses, by name. Never in git (ADR 0025)."\n  type        = map(list(string))\n  sensitive   = true\n}))
    expect { Generated::TenantRoot::File.new(tenant: "web", file: "backend.tf", bucket: "tf-state-example", access: true) }.to raise_error(ArgumentError, /only variables.tf/)
  end

  it "refuses a legacy root, a bad name, hostname, list, session or bypass path, and a hostname or path twice" do
    expect { file(tenant: "legacy/fleet") }.to raise_error(ArgumentError, /new tenant's root/)
    expect { file(name: "Web") }.to raise_error(ArgumentError, /DNS label/)
    expect { file("x") }.to raise_error(ArgumentError, "hostnames must be a list")
    expect { file([ "x" ]) }.to raise_error(ArgumentError, "each hostname must be a mapping")
    expect { file([ hosts.first.merge("hostname" => "Not A Host") ]) }.to raise_error(ArgumentError, /isn't a lowercase DNS name/)
    expect { file([ hosts.first.merge("allow" => "Owner") ]) }.to raise_error(ArgumentError, /isn't an allow list's name/)
    expect { file([ hosts.first.merge("session" => "7d") ]) }.to raise_error(ArgumentError, /session must be one of 30m, 6h, 24h, 168h, 720h/)
    expect { file([ hosts.first.merge("bypass" => "/up") ]) }.to raise_error(ArgumentError, "bypass must be a list of paths")
    [ "/", "/*", "*" ].each { |path| expect { file([ hosts.first.merge("bypass" => [ path ]) ]) }.to raise_error(ArgumentError, /would open the whole site/) }
    [ "up", "/a b", %(/"x), 1 ].each { |path| expect { file([ hosts.first.merge("bypass" => [ path ]) ]) }.to raise_error(ArgumentError, /bypass/) }
    expect { file([ hosts.first.merge("bypass" => %w[/up /up]) ]) }.to raise_error(ArgumentError, "a hostname has a bypass path twice")
    expect { file([ hosts.first, hosts.first ]) }.to raise_error(ArgumentError, "a hostname is listed twice")
    expect(described_class.bypass_refusal("/*")).to eq("This would open the whole site. To do that, remove protection instead.")
    expect(described_class.bypass_refusal("up")).to eq("A path starts with / and has no spaces or quotes.")
    expect(described_class.bypass_refusal("/webhooks/*")).to be_nil
  end
end
