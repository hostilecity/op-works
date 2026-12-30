require "rails_helper"

# The page of a change that puts an app online (ONLINE-ONE-CHANGE; mockups online-approve*.html, online-failed.html), and where it is listed.
RSpec.describe "A change that puts an app online", :signed_in, type: :request do
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let!(:web) do
    new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt8")
    app!("payments", "web-1")
  end
  let(:change) do
    OnlineRequest.new(instance: web, params: { hostname: "shop" }).submit!(actor: operator).tap do |change|
      change.update_columns(state: "waiting_for_approval", plan_hash: "h", plan_summary: { "rows" => [ { "label" => "Goes online", "value" => "shop.example.net", "note" => "To web-1, 443" } ], "effects" => [], "also" => [], "plan_hash" => "h" })
    end
  end

  def page = Nokogiri::HTML(response.body)

  before do
    StoredCatalog.record!(catalog:, commit_sha: "a" * 40)
    cloudflare_for_apps!
    state_bucket!
    allow_list!
    new_tenant!("edge", posture: "public", root_written: true, interface_identifier: "opt9")
    tunnel_on!(app!("edge", "edge-1"), name: "edge")
    change
  end

  it "is about the app, and says who takes traffic from whom" do
    get change_request_path(change)
    expect(page.at_css("h1").text).to eq("Put shop.example.net online")
    expect(page.at_css(".chg-meta").text.squish).to end_with("web-1 in payments")
    expect(page.css("#change_reach dt, #change_reach dd").map { _1.text.squish }).to eq([ "payments takes traffic", "From edge, to web-1From every instance in edge, on 443" ])
    expect(page.at_css("#technical_details").text.squish).to include("Folderstf-config/projects/network, tf-config/tenants/payments, tf-config/tenants/edge")
  end

  it "says what stays when it stopped, and what Try again does" do
    change.update_columns(state: "failed", merge_sha: "c" * 40, merged_at: Time.current, failure: "cloudflared on edge-1 didn't connect in time", touched_at: Time.current)
    change.signed_in!
    get change_request_path(change)
    expect(page.at_css("h1").text).to eq("Put shop.example.net online didn't finish")
    expect(page.at_css("#reach_stays").text).to eq("Its sign-in is in place. That stays.")
    change.reach_opened!
    get change_request_path(change)
    expect(page.at_css("#change_notice").text.squish).to eq("shop.example.net isn't online yet. Its sign-in is in place, and payments takes traffic from edge now. That stays. cloudflared on edge-1 didn't connect in time Try again View log Checks it again, then asks you to approve.")
  end

  it "can't be rejected once main has it and its sign-in isn't there" do
    get change_request_path(change)
    expect(page.css("#reject_change")).to be_any
    change.update_columns(merge_sha: "c" * 40, merged_at: Time.current, reach: nil)
    get change_request_path(change)
    expect([ page.css("#reject_change").size, page.at_css("#reach_started").text ]).to eq([ 0, "It has started, so it can't be rejected." ])
    post reject_change_request_path(change)
    expect(change.reload.state).to eq("waiting_for_approval")
    change.signed_in!
    get change_request_path(change)
    expect(page.css("#reject_change")).to be_any
  end

  it "is among the app's changes, its tunnel's and both tenants'" do
    [ { instance: "payments/web-1" }, { instance: "edge/edge-1" }, { tenant: "payments" }, { tenant: "edge" } ].each { |filter| expect(ChangeList.new(filter).scope).to include(change) }
    app!("payments", "web-2")
    expect(ChangeList.new({ instance: "payments/web-2" }).scope).not_to include(change)
    get instance_path(web)
    expect(page.text).to include("Put shop.example.net online")
  end
end
