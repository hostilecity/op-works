require "rails_helper"

# Request instance into a tenant with several rails (RAILS-CREATE; mockup rails-create-request.html).
RSpec.describe "Request instance: the rail", :request_steps, :signed_in, type: :request do
  let(:image) { { label: "debian13-2026-w50", ovf_path: "/rails/storage/images/debian13-2026-w50.ova" } }
  let!(:small) { InstanceType.create!(name: "S", vcpus: 1, memory_gb: 2, disk_gb: 40) }
  let(:defaults) { { family: "debian13", tenant: "shop", name: "web-1", size: small.id.to_s } }
  let!(:shop) { railed_tenant!("shop", "public", "protected", "private") }

  before do
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return(image)
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
    cloudflare_checked!("example.net")
    vm_access!
  end

  def shown = page.css("fieldset[data-request-step-target=rails]").reject { _1["hidden"] }
  def rails = shown.sole.css("label").to_h { |label| [ label.at_css("b").text, [ label.at_css("span").text, label.at_css("input").then { |input| input["checked"] ? :chosen : input["disabled"] ? :off : :open } ] ] }

  it "offers the tenant's rails with Protected chosen, and writes the one chosen to its file" do
    get new_vm_request_path(tenant: "shop")
    follow_redirect! while response.redirect?
    expect(rails).to eq("Public" => [ "Tunnels, runners", :open ], "Protected" => [ "Apps and services", :chosen ], "Private" => [ "Databases", :open ])

    ask(rail: "private", name: "db-1", review: true)
    expect(page.css("dt").to_h { [ _1.text, _1.next_element.text.squish ] }).to include("Rail" => "Private")
    press("review", button: { go: "instance" })
    follow
    expect(rails["Private"].last).to eq(:chosen)
    ask(rail: "private", name: "db-1")
    change = ChangeRequest.find_by!(kind: "request")
    expect(change.files.sole.fetch("write")).to include("name" => "db-1", "network" => "tenant", "rail" => "private")
  end

  it "asks for one, and refuses one that is full, isn't ready or isn't the tenant's" do
    ask(rail: nil)
    expect(page.at_css("#vm_request_rail_error").text.squish).to eq("Rail is required")
    12.times { |i| on_rail!(shop, "app-#{i}", "protected") }
    expect(VmRequest.rail_refusal(shop.reload, shop.all_rails[1])).to be_nil
    on_rail!(shop, "app-12", "protected")
    ask(rail: "protected")
    expect(rails).to include("Protected" => [ "Is full", :off ])
    expect(page.at_css("#vm_request_rail_error").text.squish).to include("full")

    shop.write_rail!(shop.reload.all_rails.last, state: "awaiting_assignment", interface_identifier: nil)
    ask(rail: "private")
    expect(rails).to include("Private" => [ "Isn't ready yet", :off ], "Public" => [ "Tunnels, runners", :open ])
    expect(ChangeRequest.count).to eq(0)
  end

  it "asks nothing for a tenant with one rail, and shows only the chosen tenant's" do
    railed_tenant!("ci", "public")
    railed_tenant!("pay", "protected", "private")
    get new_vm_request_path(tenant: "ci")
    follow_redirect! while response.redirect?
    expect(page.css("fieldset[data-request-step-target=rails]")).to be_empty
    another_request!
    open_step("instance")
    expect(page.css("fieldset[data-request-step-target=rails]").map { [ _1["data-tenant"], _1["hidden"].nil? ] }).to eq([ [ "pay", false ], [ "shop", false ] ])
    # One that a rail was added to: its first rail is chosen like any other, and its instances' files still name none.
    old = new_tenant!("old", posture: "protected", root_written: true, interface_identifier: "opt9")
    old.write_rail!(old.add_rail!("public"), state: "ready", interface_identifier: "opt10")
    another_request!
    ask(tenant: "old", rail: "protected", name: "app-1", review: true)
    expect(page.css("dt").to_h { [ _1.text, _1.next_element.text.squish ] }).to include("Rail" => "Protected")
    ask(tenant: "old", rail: "protected", name: "app-1")
    expect(ChangeRequest.last.files.sole["write"]).to include("name" => "app-1", "network" => "tenant").and(satisfy { !_1.key?("rail") })
    another_request!
    ask(tenant: "ci", name: "runner-1")
    expect(ChangeRequest.last).to have_attributes(root: "ci", files: [ { "write" => include("rail" => "public") } ])
  end
end
