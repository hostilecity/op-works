require "rails_helper"

# An instance's Access card (ACCESS-POLICIES, FR-6.2, FR-6.3; mockup access.html) and its network (NETWORK-SHOW).
RSpec.describe "Instance access", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let!(:fleet) { Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, dns_name: "fleet-vm.hostilecity.net") }
  let!(:ci) { Instance.create!(tenant: "legacy/platform", name: "ci", address: "module.ci", in_git: true, in_state: true, dns_name: "ci-vm.hostilecity.net") }

  def page = Nokogiri::HTML(response.body)

  def card = page.at_css("section[aria-labelledby=access_heading]")

  def merged(state)
    ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "applied", merge_sha: "c" * 40, merged_at: Time.current,
                          files: [ { "access" => { "name" => "fleet", "state" => state } } ], **ChangeRequest.requested_by(operator))
  end

  it "shows nothing exposed, asks for an unknown network, and opens an exposure's change" do
    get instance_path(fleet, tab: "access")
    expect(card.text).to include("Network: not known", "Nothing. Exposing ports allows no traffic until access is granted.")
    expect(page.css("dl div").map { _1.css("dt, dd").map(&:text).join(" ").squish }).to include("Network Not recorded: created before the console")
    expect(card.at_css("select#access_request_network")).to be_present

    post change_access_instance_path(fleet), params: { access_request: { operation: "expose", name: "postgres", ports: "5432", protocol: "TCP", network: "protected" } }
    change = ChangeRequest.last
    expect(response).to redirect_to(change_request_path(change))
    expect(change).to have_attributes(root: "network", kind: "access")
  end

  it "lists exposures and their grants, flags one OPNsense can't enforce, and offers revoke and grant" do
    merged({ "network" => "protected", "host" => "fleet-vm.hostilecity.net", "exposures" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } },
             "grants" => [ { "id" => "g000001", "exposure" => "postgres", "from" => "network", "source" => "protected", "reason" => "same lan" },
                           { "id" => "g000002", "exposure" => "postgres", "from" => "internet", "wan_port" => 15_432 } ], "egress" => [] })
    get instance_path(fleet, tab: "access")
    expect(card.text).to include("Network: protected", "postgres", "5432/tcp", "Network: protected", "Same network: not enforced", "same lan", "Internet, WAN port 15432")
    expect(card.css("button").map(&:text)).to include("Revoke", "Stop exposing")
    expect(card.at_css("select#access_request_exposure")).to be_present

    post change_access_instance_path(fleet), params: { access_request: { operation: "grant", exposure: "postgres", from: "instance", source: "ghost" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(card.text).to include("Nothing was opened.", "Ghost isn't an instance a grant can come from")
  end

  it "says why access can't change while a change is open, and shows the network a console-made VM was requested on" do
    open = ChangeRequest.create!(root: "network", title: "x", kind: "access", state: "waiting_for_approval",
                                 files: [ { "delete" => "tf-config/projects/network/access_fleet.tf" } ], **ChangeRequest.requested_by(operator))
    ChangeRequest.create!(root: "legacy/fleet", title: "x", kind: "request", state: "applied", merge_sha: "d" * 40, merged_at: Time.current,
                          files: [ { "write" => { "name" => "fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
                                                  "image_ovf" => "/rails/storage/images/d.ova", "network" => "private" } } ], **ChangeRequest.requested_by(operator))
    get instance_path(fleet, tab: "access")
    expect(card.text).to include("Change ##{open.id} for fleet's access is still open.")
    expect(card.css("form").map { _1["action"] }).to eq([ sync_aliases_path ]) # nothing to change while it's open; Sync now still reads
    expect(page.css("dl div").map { _1.css("dt, dd").map(&:text).join(" ").squish }).to include("Network Legacy private /24")
  end

  describe "egress to OPNsense's aliases (ACCESS-EGRESS)" do
    let(:state) { { "network" => "protected", "host" => "fleet-vm.hostilecity.net", "exposures" => {}, "grants" => [],
                    "egress" => [ { "id" => "e000001", "alias" => "gone_alias", "ports" => "443", "protocol" => "TCP", "reason" => "old" } ] } }

    it "offers the aliases the last sync found, flags a grant whose alias is gone, and opens an egress change" do
      OpnsenseAlias.create!(name: "fastly_public", alias_type: "urljson", description: "Fastly", seen_at: 1.hour.ago)
      OpnsenseAlias.create!(name: "gone_alias", alias_type: "host", seen_at: 2.days.ago, missing_since: 1.hour.ago)
      merged(state)
      get instance_path(fleet, tab: "access")
      expect(card.text).to include("gone_alias", "Not in OPNsense at the last sync", "Aliases read from OPNsense about 1 hour ago.")
      expect(card.at_css("select#access_request_alias").css("option").map { _1["value"] }).to eq([ "fastly_public" ])

      post change_access_instance_path(fleet), params: { access_request: { operation: "egress", alias: "fastly_public", ports: "443", protocol: "TCP", reason: "gems" } }
      expect(response).to redirect_to(change_request_path(ChangeRequest.last))
      expect(ChangeRequest.last.files.first["access"]["state"]["egress"].map { _1["alias"] }).to eq(%w[gone_alias fastly_public])
    end

    it "says the aliases haven't been read, and starts a read with Sync now once OPNsense is set up" do
      get instance_path(fleet, tab: "access")
      expect(card.text).to include("OPNsense's aliases haven't been read yet.")
      post sync_aliases_path, params: { instance_id: fleet.id }
      expect(response).to redirect_to(instance_path(fleet, tab: "access"))
      expect(flash[:alert]).to eq("Set up OPNsense in Settings, Integrations first.")

      Integration.transaction { Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator) }
      expect { post sync_aliases_path }.to change { Run.where(job_type: "alias_sync").count }.by(1)
      expect(response).to redirect_to(instances_path)
      expect(flash[:notice]).to eq("Reading OPNsense's aliases.")
      post sync_aliases_path, params: { instance_id: fleet.id }
      expect(flash[:notice]).to eq("A read of OPNsense's aliases is already on its way.")
    end
  end
end
