require "rails_helper"

# Destructive actions require typing the resource's name (FR-S.3). Retiring an instance (P2) is the first user; until
# then it is tested through a controller that exists only in this spec.
class RetireProbeController < ApplicationController
  include ConfirmsName

  FORM = <<~ERB.freeze
    <%= form_with url: "/retire-probe", method: :post do %><%= render "shared/confirm_name", name: "stg-fleet", button: "Retire" %><% end %>
  ERB

  def form = render(inline: FORM, layout: "application")

  def create
    return refuse_unconfirmed_name("stg-fleet", inline: FORM, layout: "application") unless name_confirmed?("stg-fleet")

    render plain: "retired"
  end
end

RSpec.describe "Typing the name to confirm", :signed_in, type: :request do
  before(:all) do
    Rails.application.reload_routes_unless_loaded
    routes = Rails.application.routes
    routes.disable_clear_and_finalize = true
    routes.draw do
      get "retire-probe", to: "retire_probe#form"
      post "retire-probe", to: "retire_probe#create"
    end
  ensure
    routes.disable_clear_and_finalize = false
  end

  after(:all) { Rails.application.reload_routes! }

  def page = Nokogiri::HTML(response.body)

  it "draws the box with the name to type and a button the controller enables" do
    get "/retire-probe"
    box = page.at_css("[data-controller=confirm-name][data-confirm-name-expected-value=stg-fleet]")
    expect(box.at_css("label[for=confirm_name]").text.squish).to eq("Type stg-fleet to confirm")
    expect(box.at_css("input#confirm_name[name=confirm_name][required]")).to be_present
    expect(box.at_css("button[type=submit][data-confirm-name-target=button]").text).to eq("Retire")
  end

  it "refuses on the server unless the name is typed exactly, showing the form again with the reason" do
    [ nil, "", "stg-flee", "STG-FLEET", "stg-fleet-2", "stg fleet" ].each do |typed|
      post "/retire-probe", params: { confirm_name: typed }
      expect(response).to have_http_status(:unprocessable_content), typed.inspect
      expect(response.media_type).to eq("text/html")
      expect(page.at_css("#confirm_name_error[role=alert]").text).to include("Nothing was done: type stg-fleet exactly to confirm.")
      expect(page.at_css("input#confirm_name")["aria-invalid"]).to eq("true")
    end
  end

  it "ignores surrounding whitespace of any kind, as the button's script does" do
    post "/retire-probe", params: { confirm_name: "\u00a0 stg-fleet\t" }
    expect(response.body).to eq("retired")
  end
end
