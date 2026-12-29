require "rails_helper"

# The networks that a public tenant never reaches, and that no tenant's time rule leads to (RAILS-WALL, ADR 0026 section 4):
# written in the network project, which has no way to read the console's settings.
RSpec.describe "the network project's networks" do
  let(:file) { Rails.root.join("../tf-config/projects/network/tenants.tf").read }
  let(:settings) { Rails.application.config_for(:console).tenants }

  it "are the pools that the console takes tenants' networks from" do
    written = file[/tenant_pools = \{\n(.*?)\n  \}/m, 1].scan(/(\w+)\s+= "([^"]+)"/).to_h
    expect(written).to eq(settings[:postures].to_h { |posture, pool| [ posture.to_s, pool[:pool] ] })
  end

  it "have the old private network beside them, one of those no pool may take in" do
    old = file[/old_private_network = "([^"]+)"/, 1]
    expect(settings[:reserved][:subnets]).to include(old)
    expect(IPAddr.new("10.29.0.0/16")).to include(IPAddr.new(old))
  end

  # A plan can't show in which order it is applied.
  it "leave no moment without time from the gateway" do
    rule = Rails.root.join("../tf-config/modules/tenant/main.tf").read[/resource "opnsense_firewall_filter" "time" \{.*?^\}/m]
    expect(rule).to include("depends_on = [opnsense_firewall_filter.time_gateway]")
  end
end
