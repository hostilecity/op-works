require "rails_helper"

# Cloudflare Tunnel's generated file (CLOUDFLARE-TUNNEL-SERVICE, ADR 0004): the module call terraform fmt leaves as it
# is, and the tunnel's credential as a sensitive root output, every value checked before it reaches HCL.
RSpec.describe Generated::TunnelFile do
  before { new_tenant!("apps", posture: "protected", root_written: true) }

  def file(**changes) = described_class.new(tenant: "apps", name: "cloudflared", tunnel_name: "apps", account_id: "fedcba9876543210fedcba9876543210", dns_zone: "hostilecity.net",
                                            routes: [ "shadetree.hostilecity.net", "fleet.hostilecity.net" ], **changes)

  it "renders the module call and the credential output under the generated header, routes sorted" do
    expect(file.path).to eq("tf-config/tenants/apps/instance_cloudflared.tunnel.tf")
    expect(file.declarations).to eq([ %w[module tunnel_cloudflared], %w[output tunnel_cloudflared_credential] ])
    expect(Generated::Header.state(file.content)).to eq(:intact)
    expect(file.body).to eq(<<~HCL)
      module "tunnel_cloudflared" {
        source = "../../modules/cloudflare_tunnel"

        account_id = "fedcba9876543210fedcba9876543210"
        name       = "apps"
        dns_zone   = "hostilecity.net"
        routes     = ["fleet.hostilecity.net", "shadetree.hostilecity.net"]
      }

      # The tunnel's credential: only the worker reads it, for the Ansible run that writes it on cloudflared (never logged).
      output "tunnel_cloudflared_credential" {
        value     = module.tunnel_cloudflared.credential
        sensitive = true
      }
    HCL
    expect(file(routes: []).body).to include("  routes     = []\n")
    expect(described_class.path_for("legacy/fleet", "edge")).to eq("tf-config/projects/fleet/instance_edge.tunnel.tf")
    expect(described_class::PATH.match("tf-config/tenants/apps/instance_cloudflared.tunnel.tf")[:name]).to eq("cloudflared")
    expect(described_class::PATH.match?("tf-config/tenants/apps/instance_cloudflared.tf")).to be(false)
  end

  it "matches the rendered copy Infra CI checks with terraform fmt and validate (tf-config/test-tunnel/example)" do
    fixture = Rails.root.join("../tf-config/test-tunnel/example/instance_cloudflared.tunnel.tf")
    expect(fixture.read).to eq(file.content), "render it again: File.write(fixture, file.content) from this spec's values"
    expect(Rails.root.join("../.github/workflows/infra-ci.yml").read).to include("tf-config/test-tunnel/*/")
    variables = Rails.root.join("../tf-config/modules/cloudflare_tunnel/variables.tf").read.scan(/^variable "(\w+)"/).flatten
    expect(file.body[/\Amodule.*?^}/m].scan(/^  (\w+) +=/).flatten - [ "source" ]).to match_array(variables)
  end

  # TUNNEL-ROUTE-TAKEOVER. The import reads a record's name back short, and another name would replace it.
  it "imports a record taken over as a resource of its own, by its short name, and lets one go without deleting it" do
    ids = "#{'a' * 32}/#{'b' * 32}"
    taken = described_class.new(tenant: "apps", name: "edge", tunnel_name: "edge", account_id: "fedcba9876543210fedcba9876543210", dns_zone: "hostilecity.net",
                                routes: %w[app.staging.hostilecity.net fleet.hostilecity.net], takeovers: { "app.staging.hostilecity.net" => ids }, let_go: [ "old.hostilecity.net" ])
    expect(taken.body).to include('  routes     = ["fleet.hostilecity.net"]').and end_with(<<~HCL)
      }

      # app.staging.hostilecity.net's DNS record was there before its route here: Terraform imports it and changes its target in place.
      import {
        to = cloudflare_record.route_app_staging_hostilecity_net
        id = "#{ids}"
      }

      resource "cloudflare_record" "route_app_staging_hostilecity_net" {
        zone_id = "#{'a' * 32}"
        name    = "app.staging"
        content = "${module.tunnel_edge.tunnel_id}.cfargotunnel.com"
        type    = "CNAME"
        proxied = true
        ttl     = 1

        lifecycle {
          ignore_changes = [comment, tags]
        }
      }

      # old.hostilecity.net's DNS record points to another tunnel: Terraform stops managing it and leaves it as it is.
      removed {
        from = cloudflare_record.route_old_hostilecity_net

        lifecycle {
          destroy = false
        }
      }
    HCL
    expect(taken.body).not_to include("allow_overwrite")
    expect(taken.declarations.last).to eq([ "resource", 'cloudflare_record" "route_app_staging_hostilecity_net' ])
    expect(described_class.hostname_at(described_class.record_address("app-1.staging.hostilecity.net"))).to eq("app-1.staging.hostilecity.net")
    expect(described_class.hostname_at("module.edge.cloudflare_record.this[0]")).to be_nil
    fixture = Rails.root.join("../tf-config/test-tunnel/example/instance_edge.tunnel.tf")
    expect(fixture.read).to eq(taken.content), "render it again: File.write(fixture, taken.content)"
  end

  it "refuses a record taken over with no route or no ID, and one let go that still has a route" do
    expect { file(takeovers: { "x.hostilecity.net" => "#{'a' * 32}/#{'b' * 32}" }) }.to raise_error(ArgumentError, /needs a route/)
    expect { file(takeovers: { "fleet.hostilecity.net" => "r1" }) }.to raise_error(ArgumentError, /Cloudflare's IDs/)
    expect { file(let_go: [ "fleet.hostilecity.net" ]) }.to raise_error(ArgumentError, /without a route/)
  end

  it "refuses anything that isn't a value it knows" do
    expect { file(tenant: "nope") }.to raise_error(ArgumentError, 'unknown tenant "nope"')
    expect { file(name: "Bad_name") }.to raise_error(ArgumentError, "name must be a lowercase DNS label")
    expect { file(tunnel_name: "Apps \"x\"") }.to raise_error(ArgumentError, "the tunnel's name must be a lowercase name")
    expect { file(account_id: "acct") }.to raise_error(ArgumentError, "the account ID must be Cloudflare's, 32 hexadecimal characters")
    expect { file(dns_zone: "hostilecity.net\"") }.to raise_error(ArgumentError, "the DNS zone must be a zone's name, such as hostilecity.net")
    expect { file(routes: [ "shop.example.org" ]) }.to raise_error(ArgumentError, "shop.example.org isn't a hostname in hostilecity.net")
    expect { file(routes: [ "*.hostilecity.net" ]) }.to raise_error(ArgumentError, "*.hostilecity.net isn't a hostname in hostilecity.net")
  end

  it "is a file the writer writes and deletes, refusing another file declaring its names" do
    root = Pathname(Dir.mktmpdir)
    FileUtils.mkdir_p(root.join("tf-config/tenants/apps"))
    writer = Generated::Writer.new(root)
    expect(writer.write(file)).to eq(:created)
    expect(writer.write(file(routes: []))).to eq(:updated)
    expect(writer.delete(file.path)).to eq(:deleted)
    root.join("tf-config/tenants/apps/other.tf").write(%(module "tunnel_cloudflared" {\n}\n))
    expect { writer.write(file) }.to raise_error(Generated::Refused, /already declared in tf-config\/tenants\/apps\/other.tf/)
  ensure
    FileUtils.rm_rf(root)
  end
end
