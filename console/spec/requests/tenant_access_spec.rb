require "rails_helper"

# The Access card of a VM in its project's tenant (ACCESS-SEGMENTS, ADR 0021 section 3; mockup instance-v2-access.html).
RSpec.describe "Tenant access", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let!(:fleet_tenant) { new_tenant!("fleet", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9") }
  let!(:shadetree_tenant) { new_tenant!("shadetree", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", state: "ready", interface_identifier: "opt10") }
  let!(:sandbox) { Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, dns_name: "sandbox-vm.hostilecity.net") }
  let!(:fleet) { Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, dns_name: "fleet-vm.hostilecity.net") }
  let!(:lb) { Instance.create!(tenant: "legacy/platform", name: "lb", address: "module.lb", in_git: true, in_state: true, dns_name: "lb-vm.hostilecity.net") }

  def page = Nokogiri::HTML(response.body)

  def card = page.at_css("section[aria-labelledby=access_heading]")

  # Moved into its tenant: main's instance file names the tenant's port group, as the last plan read it.
  def moved(instance) = instance.update!(network: "tenant")

  def access(name, state)
    ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "applied", merge_sha: "c" * 40, merged_at: Time.current,
                          files: [ { "access" => { "name" => name, "state" => state } } ], **ChangeRequest.requested_by(operator))
  end

  it "offers tenants, legacy /24s and legacy VMs as sources, never the internet for a protected tenant, and shows the tenant's egress" do
    moved(sandbox)
    moved(fleet)
    access("sandbox", { "network" => "tenant", "tenant" => "fleet", "host" => "sandbox-vm.hostilecity.net", "exposures" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } },
                        "grants" => [ { "id" => "g000001", "exposure" => "postgres", "from" => "tenant", "source" => "shadetree" },
                                      { "id" => "g000002", "exposure" => "postgres", "from" => "instance", "source" => "fleet", "source_host" => "fleet-vm.hostilecity.net", "source_network" => "protected" } ],
                        "egress" => [] })
    access("fleet", { "network" => "tenant", "tenant" => "fleet", "host" => "fleet-vm.hostilecity.net", "exposures" => {}, "grants" => [],
                      "egress" => [ { "id" => "e000001", "alias" => "smtp_relay", "ports" => "587", "protocol" => "TCP" } ] })
    get instance_path(sandbox, tab: "access")
    expect(card.text).to include("Network: tenant fleet", "Tenant shadetree", "fleet moved into a tenant: grant from its tenant, then revoke this",
                                 "Already allowed inside this tenant", "From tenant fleet, so for all its VMs", "smtp_relay", "granted on fleet")
    expect(card.css("select#access_request_from option").pluck("value")).to eq(%w[tenant network instance])
    expect(card.css("select#access_request_source optgroup").to_h { [ _1["label"], _1.css("option").pluck("value") ] })
      .to eq("Tenants (ready)" => %w[fleet shadetree], "Legacy /24s" => %w[public protected private], "VMs on a legacy /24" => [ "lb" ])
    expect(card.at_css("#access_request_wan_port")).to be_nil
    expect(card.at_css("#access_request_confirm_same_network")).to be_nil
    expect(card.at_css("ul li a")).to have_attributes(text: "fleet")
    expect(card.at_css("ul li a")["aria-label"]).to eq("Stop on fleet's Access tab")
    expect(card.css(".font-mono.break-all").map(&:text)).to include("tf-config/projects/network/access_sandbox.tf")

    access("sandbox", { "network" => "tenant", "tenant" => "fleet", "host" => "sandbox-vm.hostilecity.net", "exposures" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } },
                        "grants" => [ { "id" => "g000003", "exposure" => "postgres", "from" => "tenant", "source" => "fleet" } ], "egress" => [] })
    get instance_path(sandbox, tab: "access") # granted from fleet before sandbox moved there: needless now
    expect(card.text).to include("Already allowed inside this tenant: revoke this")
    fleet.update!(file_values: { "name" => "fleet", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "Hard disk 1", "fleet_agent" => true },
                  observed_at: Time.current)
    get instance_path(fleet, tab: "settings") # retiring fleet takes the tenant's egress it holds
    expect(page.at_css("section#retire").text.squish).to include("Tenant fleet loses egress to smtp_relay on 587/tcp: fleet's access file holds it for the whole tenant.")

    post change_access_instance_path(sandbox), params: { access_request: { operation: "grant", exposure: "postgres", from: "tenant", source: "fleet" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(card.at_css(".notice-alert").text).to include("Already allowed inside this tenant")

    fleet_tenant.update!(posture: "private")
    get instance_path(sandbox, tab: "access")
    expect(card.text).to include("sandbox is in a private tenant: it takes no grants")
    expect(card.at_css("select#access_request_from")).to be_nil
  end
end
