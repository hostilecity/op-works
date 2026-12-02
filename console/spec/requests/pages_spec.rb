require "rails_helper"

# P1-APP: the console's layout (FR-S.6) on every area, the project picker (FR-S.7) and the
# security headers (NFR-1).
RSpec.describe "Console pages", :signed_in do
  areas = {
    "/" => "Overview",
    "/instances" => "Instances",
    "/images" => "Images",
    "/services" => "Services",
    "/backups" => "Backups",
    "/activity" => "Activity"
  }

  areas.each do |path, title|
    it "renders #{title} with the console layout and marks it in the navigation" do
      get path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("<h1 class=\"mr-4 text-[22px] font-normal\">#{title}</h1>")
      expect(response.body).to include("<title>#{title} · Homelab Cloud</title>")
      nav = response.body[/<nav[^>]*aria-label="Main".*?<\/nav>/m]
      expect(nav.scan('aria-current="page"').size).to eq(1)
      expect(nav).to match(%r{aria-current="page"[^>]*>.*?#{title}\s*</a>}m)
      expect(response.body).to include("Nothing here yet")
    end
  end

  it "lists the projects from config/console.yml in the picker" do
    get "/"

    %w[homealert fleet shadetree platform].each do |project|
      expect(response.body).to include(%(<option value="#{project}">#{project}</option>))
    end
    expect(response.body).to include(%(<option selected="selected" value="">All projects</option>))
  end

  it "keeps a known project selected and in the navigation links" do
    get "/instances", params: { project: "shadetree" }

    expect(response.body).to include(%(<option selected="selected" value="shadetree">shadetree</option>))
    expect(response.body).to include(%(href="/images?project=shadetree"))
    expect(response.body).to include("Project: <span class=\"chip\">shadetree</span>")
  end

  it "ignores a project that does not exist" do
    get "/instances", params: { project: "<script>" }

    expect(response.body).to include(%(<option selected="selected" value="">All projects</option>))
    expect(response.body).not_to include("Project: <span")
    expect(response.body).not_to include("<script>\"")
  end

  it "shows the Instances actions, with Request VM not yet available" do
    get "/instances"

    expect(response.body).to include('aria-disabled="true" title="Arrives in Phase 2"')
    expect(response.body).to include("Refresh")
  end

  it "sends a strict content security policy with a script nonce" do
    get "/"

    csp = response.headers["Content-Security-Policy"]
    expect(csp).to include("default-src 'self'")
    expect(csp).to include("frame-ancestors 'none'")
    expect(csp).to include("object-src 'none'")
    expect(csp).to match(/script-src 'self' 'nonce-[^']+'/)
    expect(response.body).not_to match(/\son[a-z]+="/) # no inline event handlers
  end

  it "answers the health check" do
    get "/up"

    expect(response).to have_http_status(:ok)
  end
end
