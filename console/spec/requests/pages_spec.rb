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
      # Overview and Activity have data from Phase 1 (P1-OVERVIEW), Images from Phase 3 (P3-BUILD), Services from Phase 4
      # (P4-INSTALL); the others wait.
      expect(response.body.include?("Nothing here yet")).to eq(%w[/ /activity /images /services].exclude?(path))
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
    expect(response.body).to include(%(href="/instances/request")) # the form never takes the top bar's project (review of ACCESS-SEGMENTS part 3)
    expect(response.body).not_to include(%(href="/instances/request?project=shadetree"))
    nav = Nokogiri::HTML(response.body).at_css("nav[aria-label=Main]")
    expect(nav.at_css("a[aria-current=page]").text.strip).to eq("Instances") # the query string doesn't lose the mark
  end

  it "ignores a project that does not exist" do
    get "/images", params: { project: "<script>" }

    expect(response.body).to include(%(<option selected="selected" value="">All projects</option>))
    expect(response.body).not_to include("Project: <span")
    expect(response.body).not_to include("project=")
    expect(response.body).not_to include("&lt;script&gt;")
  end

  it "shows the Instances actions: Request VM (P2-REQUEST) and Refresh" do
    get "/instances"

    expect(response.body).to include('href="/instances/request"', "Request VM", "Refresh")
  end

  it "sends a strict content security policy with a script nonce" do
    get "/"

    csp = response.headers["Content-Security-Policy"]
    expect(csp).to include("default-src 'self'")
    expect(csp).to include("frame-ancestors 'none'")
    expect(csp).to include("object-src 'none'")
    # Sign-in's form redirects to Google, and browsers check that redirect against form-action: Google's sign-in host
    # and nothing else (the first deploy's button did nothing with 'self' alone).
    expect(csp[/form-action [^;]+/]).to eq("form-action 'self' https://accounts.google.com")
    expect(csp).to match(/script-src 'self' 'nonce-[^']+'/)
    expect(csp).to match(/style-src 'self' 'nonce-[^']+'/) # Turbo's progress bar is a nonced <style>
    expect(response.body).not_to match(/\son[a-z]+="/) # no inline event handlers

    # Every script and module preload carries the header's nonce, or the browser would block the page's JavaScript.
    nonce = csp[/script-src 'self' 'nonce-([^']+)'/, 1]
    scripts = Nokogiri::HTML(response.body).css("script, link[rel=modulepreload]")
    expect(scripts).not_to be_empty
    expect(scripts.map { |tag| tag["nonce"] }).to all(eq(nonce))
  end

  it "turns away an outdated browser (allow_browser)" do
    get "/", headers: { "User-Agent" => "Mozilla/5.0 (Windows NT 6.1; Trident/7.0; rv:11.0) like Gecko" }

    expect(response).to have_http_status(:not_acceptable)
  end

  it "answers the health check" do
    get "/up"

    expect(response).to have_http_status(:ok)
  end
end
