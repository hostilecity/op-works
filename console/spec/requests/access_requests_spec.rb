require "rails_helper"

# An instance's Access card (ACCESS-POLICIES, FR-6.2, FR-6.3; mockup access.html) and its network (NETWORK-SHOW).
RSpec.describe "Instance access", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let!(:fleet) { Instance.create!(project: "fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, dns_name: "fleet-vm.hostilecity.net") }
  let!(:ci) { Instance.create!(project: "platform", name: "ci", address: "module.ci", in_git: true, in_state: true, dns_name: "ci-vm.hostilecity.net") }

  def page = Nokogiri::HTML(response.body)

  def card = page.at_css("section[aria-labelledby=access_heading]")

  def merged(state)
    ChangeRequest.create!(project: "network", title: "x", kind: "access", state: "applied", merge_sha: "c" * 40, merged_at: Time.current,
                          files: [ { "access" => { "name" => "fleet", "state" => state } } ], **ChangeRequest.requested_by(operator))
  end

  it "shows nothing exposed, asks for an unknown network, and opens an exposure's change" do
    get instance_path(fleet)
    expect(card.text).to include("Network: not known", "Nothing. Exposing ports allows no traffic until access is granted.")
    expect(page.text).to include("Not recorded: created before the console")
    expect(card.at_css("select#access_request_network")).to be_present

    post change_access_instance_path(fleet), params: { access_request: { operation: "expose", name: "postgres", ports: "5432", protocol: "TCP", network: "protected" } }
    change = ChangeRequest.last
    expect(response).to redirect_to(change_request_path(change))
    expect(change).to have_attributes(project: "network", kind: "access")
  end

  it "lists exposures and their grants, flags one OPNsense can't enforce, and offers revoke and grant" do
    merged({ "network" => "protected", "host" => "fleet-vm.hostilecity.net", "exposures" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } },
             "grants" => [ { "id" => "g000001", "exposure" => "postgres", "from" => "network", "source" => "protected", "reason" => "same lan" },
                           { "id" => "g000002", "exposure" => "postgres", "from" => "internet", "wan_port" => 15_432 } ], "egress" => [] })
    get instance_path(fleet)
    expect(card.text).to include("Network: protected", "postgres", "5432/tcp", "Network: protected", "Same network: not enforced", "same lan", "Internet, WAN port 15432")
    expect(card.css("button").map(&:text)).to include("Revoke", "Stop exposing")
    expect(card.at_css("select#access_request_exposure")).to be_present

    post change_access_instance_path(fleet), params: { access_request: { operation: "grant", exposure: "postgres", from: "instance", source: "ghost" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(card.text).to include("Nothing was opened.", "Ghost isn't an instance a grant can come from")
  end

  it "says why access can't change while a change is open, and shows the network a console-made VM was requested on" do
    open = ChangeRequest.create!(project: "network", title: "x", kind: "access", state: "waiting_for_approval",
                                 files: [ { "delete" => "tf-config/projects/network/access_fleet.tf" } ], **ChangeRequest.requested_by(operator))
    ChangeRequest.create!(project: "fleet", title: "x", kind: "request", state: "applied", merge_sha: "d" * 40, merged_at: Time.current,
                          files: [ { "write" => { "name" => "fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest",
                                                  "image_ovf" => "/rails/storage/images/d.ova", "network" => "private" } } ], **ChangeRequest.requested_by(operator))
    get instance_path(fleet)
    expect(card.text).to include("Change ##{open.id} for fleet's access is still open.")
    expect(card.css("form")).to be_empty
    expect(page.at_css("table").text).to include("Network", "private")
  end
end
