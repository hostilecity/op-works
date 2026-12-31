require "rails_helper"

# P1-APP: the console's layout (FR-S.6) on every area, no global tenant chooser (PROJECT-PAGES, FR-S.7) and the
# security headers (NFR-1).
RSpec.describe "Console pages", :signed_in do
  areas = {
    "/" => "Overview",
    "/instances" => "Instances",
    "/tenants" => "Tenants",
    "/images" => "Images",
    "/activity" => "Activity"
  }

  areas.each do |path, title|
    it "renders #{title} with the console layout and marks it in the navigation" do
      Heartbeat.beat!("worker")
      get path

      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).css("main h1").map(&:text)).to eq([ path == "/" ? "Nothing needs you" : title ]) # the Overview's says how things are (OVERVIEW-V2)
      expect(response.body).to include("<title>#{title} · Homelab Cloud</title>")
      nav = response.body[/<nav[^>]*aria-label="Main".*?<\/nav>/m]
      expect(nav.scan('aria-current="page"').size).to eq(1)
      expect(nav).to match(%r{aria-current="page"[^>]*>.*?#{title}\s*</a>}m)
    end
  end

  it "has no tenant chooser in the top bar: the logo, the search, the bell and the account menu, and plain navigation links (PROJECT-PAGES)" do
    get "/images", params: { tenant: "legacy/shadetree" }

    page = Nokogiri::HTML(response.body)
    header = page.at_css("body > div > header")
    expect(header.css("select")).to be_empty
    expect(header.css("form[method=get]").map { _1["action"] }).to eq([ search_path ])
    expect(header.at_css("a")["href"]).to eq("/")
    expect(header.at_css("details.bell")).to be_present
    nav = page.at_css("nav[aria-label=Main]")
    expect(nav.css("a").map { _1.text.strip }).to eq(%w[Overview Tenants Instances Disks Images Activity Settings])
    expect(nav.css("a").pluck("href")).to all(satisfy { !_1.include?("tenant=") })
    expect(nav.at_css("a[aria-current=page]").text.strip).to eq("Images") # the query string doesn't lose the mark
    # No page outside the lists reads tenant: Images ignores it, and no link carries it on.
    expect(response.body).not_to include("tenant=")
  end

  it "has no Backups or Services page: both are on each instance's page (owner, 2026-12-17)" do
    %w[backups services].each do |area|
      expect(Rails.application.routes.url_helpers).not_to respond_to(:"#{area}_path")
      get "/#{area}"
      expect(response).to have_http_status(:not_found)
    end
  end

  it "marks Tenants in the navigation on a tenant's page and on Create tenant" do
    [ legacy_tenant_path("fleet"), new_tenant_path ].each do |path|
      get path
      expect(Nokogiri::HTML(response.body).at_css("nav[aria-label=Main] a[aria-current=page]").text.strip).to eq("Tenants")
    end
  end

  it "ignores a tenant that does not exist" do
    get "/images", params: { tenant: "<script>" }

    expect(response.body).not_to include("tenant=")
    expect(response.body).not_to include("&lt;script&gt;")
  end

  it "shows the Instances actions: Request VM (P2-REQUEST) and Refresh" do
    get "/instances"

    expect(Nokogiri::HTML(response.body).css(".ax").text.squish).to eq("Refresh Request instance")
    expect(response.body).to include("href=\"/instances/request\"")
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
    # Its own style is allowed by its hash, for this answer only.
    style = Nokogiri::HTML5(response.body).at_css("style").text
    allowed = response.headers["Content-Security-Policy"][/style-src ([^;]+)/, 1]
    expect(allowed).to include("'sha256-#{Digest::SHA256.base64digest(style)}'").and match(/\A'self' /)
    expect(allowed).not_to include("unsafe-inline")
    get "/up"
    expect(response.headers["Content-Security-Policy"].to_s).not_to include("sha256-")
  end

  it "answers the health check" do
    get "/up"

    expect(response).to have_http_status(:ok)
  end
end
