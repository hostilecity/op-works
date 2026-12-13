require "rails_helper"

# P1-APP: the console's layout (FR-S.6) on every area, no global project chooser (PROJECT-PAGES, FR-S.7) and the
# security headers (NFR-1).
RSpec.describe "Console pages", :signed_in do
  areas = {
    "/" => "Overview",
    "/instances" => "Instances",
    "/projects" => "Projects",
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
      expect(response.body.include?("Nothing here yet")).to eq(%w[/ /activity /images /services /projects].exclude?(path))
    end
  end

  it "has no project chooser in the top bar: the logo, the bell and the account menu, and plain navigation links (PROJECT-PAGES)" do
    get "/images", params: { project: "shadetree" }

    page = Nokogiri::HTML(response.body)
    header = page.at_css("body > div > header")
    expect(header.css("select, form[method=get]")).to be_empty
    expect(header.at_css("a")["href"]).to eq("/")
    expect(header.at_css("details.bell")).to be_present
    nav = page.at_css("nav[aria-label=Main]")
    expect(nav.css("a").map { _1.text.strip }).to eq(%w[Overview Instances Projects Images Services Backups Activity Settings])
    expect(nav.css("a").pluck("href")).to all(satisfy { !_1.include?("project=") })
    expect(nav.at_css("a[aria-current=page]").text.strip).to eq("Images") # the query string doesn't lose the mark
    # No page outside the lists reads project: Images ignores it, and no link carries it on.
    expect(response.body).not_to include("project=")
  end

  it "marks Projects in the navigation on a project's page and on Create tenant" do
    [ project_path("fleet"), new_tenant_path ].each do |path|
      get path
      expect(Nokogiri::HTML(response.body).at_css("nav[aria-label=Main] a[aria-current=page]").text.strip).to eq("Projects")
    end
  end

  it "ignores a project that does not exist" do
    get "/images", params: { project: "<script>" }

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
