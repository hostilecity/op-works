require "rails_helper"

# The top bar's search (FIND-ANYTHING, FR-S.6; mockups search-*.html). SEARCH_DUMPS=<folder> saves its page.
RSpec.describe "Search", :signed_in, type: :request do
  before { Heartbeat.beat!("worker") }

  # { kind => [ [ name, the line under it, where it goes ] ] }
  def found(text)
    get found_path(q: text)
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css(".find-list")["data-count"].to_i).to eq(page.css("a").size)
    page.css("h2").to_h { |h2| [ h2.text, h2.next_element.css("a").map { |a| [ a.at_css("strong").text, a.at_css("small")&.text, a["href"] ] } ] }
  end

  def names(text) = found(text).transform_values { |rows| rows.map(&:first) }

  def change!(name, title: "Resize #{name}", kind: "resize", root: "shop", state: "applied", created_at: Time.utc(2026, 12, 23), **attributes)
    ChangeRequest.new(root:, title:, kind:, state:, files: [ { "write" => { "name" => name } } ], target_path: "tf-config/tenants/#{root}/instance_#{name}.tf", created_at:,
                      **ChangeRequest.requested_by(operator), **attributes).tap { _1.save!(validate: false) }
  end

  def volume!(name, instance: nil, **) = Volume.create!(tenant: "shop", address: "module.x.volume[\"#{name}-#{instance}\"]", path: "volumes/#{name}-#{instance}.vmdk", name:, instance_name: instance, declared_gb: 100, observed_at: Time.current, **)

  let!(:shop) { overview_tenant!("shop") }
  let!(:db) { overview_vm!("db-1", "shop", ipv4: "10.28.192.6") }
  let!(:web) { overview_vm!("web-1", "shop", ipv4: "10.28.192.16", services: { "docker" => { "hostname" => "store.example.com", "note" => "db-1 isn't here" } }) }

  it "finds an instance with its disks and changes, by kind, each a link to its page" do
    change = change!("db-1")
    change!("web-1")
    expect(found("db-1")).to eq("Instances" => [ [ "db-1", "shop, 10.28.192.6", instance_path(db) ] ],
                                "Disks" => [ [ "System disk", "db-1, 40 GB", instance_path(db, tab: "disks") ] ],
                                "Changes" => [ [ "Resized db-1", "shop, 23 Dec", change_request_path(change) ] ])
  end

  it "finds an address: the instance that has it, the whole one before those it begins, or the tenant whose network it is in" do
    expect(found("10.28.192.6")).to eq("Instances" => [ [ "db-1", "shop, 10.28.192.6", instance_path(db) ] ])
    overview_vm!("a-1", "shop", ipv4: "10.28.192.60")
    expect(names("10.28.192.6")).to eq("Instances" => %w[db-1 a-1])
    free = shop.network.to_range.to_a.last.to_s
    expect(found(free)).to eq("Tenants" => [ [ "shop", "Public, #{shop.cidr}", tenant_path("shop") ] ])
    expect(names(shop.cidr)).to eq("Tenants" => %w[shop])
    expect([ found("10.99.0.1"), found("999.1.1.1") ]).to all(eq({}))
    expect(response.body).to include("Nothing found")
  end

  it "finds an instance by its DNS name and by a public hostname, and says which" do
    expect(found("db-1.example")["Instances"]).to eq([ [ "db-1", "shop, db-1.example.net", instance_path(db) ] ])
    expect(found("STORE.")).to eq("Instances" => [ [ "web-1", "shop, store.example.com", instance_path(web) ] ])
    # A service's other inputs aren't looked at: they aren't names of anything.
    expect(found("isn't here")).to eq({})
  end

  it "finds tenants, legacy ones too, and volumes, attached or not" do
    expect(found("platform")).to eq("Tenants" => [ [ Tenants::Roots.label("legacy/platform"), nil, legacy_tenant_path("platform") ] ])
    volume!("data", instance: "db-1")
    volume!("data-old")
    expect(found("data")).to eq("Disks" => [ [ "data", "db-1, 100 GB", disks_path(q: "data") ], [ "data-old", "Not attached, 100 GB", disks_path(q: "data-old") ] ])
    expect(names("db-1")["Disks"]).to eq([ "System disk", "data" ])
  end

  it "finds a change by its number, its title or a name it had" do
    old = change!("ledger-1", title: "Rename queue-1 to ledger-1", kind: "rename", renamed_from: "queue-1")
    newer = change!("ledger-1", state: "rejected")
    expect(found("##{old.id}")["Changes"]).to eq([ [ "Renamed queue-1 to ledger-1", "##{old.id}, shop, 23 Dec", change_request_path(old) ] ])
    expect(found("queue-1")["Changes"].map(&:last)).to eq([ change_request_path(old) ])
    expect(found("ledger-1")["Changes"].map(&:last)).to eq([ change_request_path(newer), change_request_path(old) ])
  end

  it "finds a change by the words it is shown with, whichever form its title is stored in" do
    resize = change!("web-1", title: "Resize web-1 in shop to 4 vCPU, 8 GB")
    change!("db-1", title: "Resize db-1 in shop to 4 vCPU, 8 GB")
    services = change!("web-1", title: "Services on web-1 in shop", kind: "services", files: [])
    attach = change!("web-1", title: "Attach data to web-1 in shop", kind: "volume_attach")
    shown = ->(text) { found(text)["Changes"]&.map(&:first) }
    expect(shown.("resized")).to eq([ "Resized db-1", "Resized web-1" ])
    expect(shown.("Resized web-1")).to eq([ "Resized web-1" ])
    expect(shown.("resizing web-1")).to eq([ "Resized web-1" ])
    expect(found("changed services on web-1")["Changes"].map(&:last)).to eq([ change_request_path(services) ])
    expect(found("attached volume data")["Changes"].map(&:last)).to eq([ change_request_path(attach) ])
    expect(shown.("resized 100%")).to be_nil

    request = change!("web-1", title: "Request web-1 in shop", kind: "request")
    tenant = change!("tenants", title: "Create tenant media (public)", kind: "tenant", root: "network", files: [ { "tenants" => { "tenant" => "media", "step" => "create", "entries" => [] } } ])
    undone = change!("web-1", title: "Revert move #7: web-1 back in legacy/fleet", kind: "revert")
    { "Created web-1" => request, "Created tenant media" => tenant, "Undid moving web-1" => undone }.each do |text, change|
      expect(found(text)["Changes"]).to match([ [ text, anything, change_request_path(change) ] ])
    end
    expect(resize).to be_persisted
  end

  # APPLY-MAIN: a change with no file, of an instance or of its whole tenant.
  it "finds a change that puts something back, by the words on its button and by what it is of" do
    of = ->(name) { change!("x", title: "Put #{name || 'shop'} back as it should be", kind: "put_back", files: [ { "put_back" => { "name" => name } } ], target_path: "put_back/shop", state: "waiting_for_approval") }
    web, shop = of.("web-1"), nil
    expect(found("web-1")["Changes"]).to match([ [ "Put web-1 back as it should be", "shop, 23 Dec", change_request_path(web) ] ])
    web.update_columns(state: "applied")
    shop = of.(nil)
    { "put back" => [ shop, web ], "Put web-1 back" => [ web ], "putting shop back" => [ shop, web ] }.each { |text, changes| expect(found(text)["Changes"].map(&:last)).to eq(changes.map { change_request_path(_1) }), text }
  end

  it "still finds a change whose tenant was deleted since" do
    changes = %w[request resize retire access move tenant].map { |kind| change!("gone-1", title: "#{kind.humanize} gone-1", kind:, root: "ended", **({ source_root: "shop" } if kind == "move").to_h) }
    expect(found("gone-1")["Changes"].map(&:last)).to match_array(changes.last(5).map { change_request_path(_1) })
    back = change!("x", title: "Put gone-2 back as it should be", kind: "put_back", root: "ended", files: [ { "put_back" => { "name" => "gone-2" } } ], target_path: "put_back/ended")
    expect(found("gone-2")["Changes"].map(&:last)).to eq([ change_request_path(back) ])
  end

  it "finds Settings' pages, every one of which opens" do
    expect(found("opnsense")).to eq("Settings" => [ [ "OPNsense", "Networks and firewall rules", edit_integration_path("opnsense") ] ])
    expect(names("second factor")).to eq("Settings" => [ "Your account" ])
    expect(names("time zone")).to eq("Settings" => [ "Your account" ])
    helper = Class.new { include Rails.application.routes.url_helpers }.new
    Finder::SETTINGS.each do |setting|
      get helper.public_send(setting.route, *setting.argument)
      expect(response).to have_http_status(:ok), setting.name
    end
  end

  it "finds no runs, nothing removed, and only links to pages" do
    Run.create!(job_type: "plan", root: "shop", parameters: { "root" => "shop" }, state: "succeeded", **Run.starter_columns(Audit::SYSTEM))
    expect(names("plan")).to eq({})
    db.update!(removed_at: Time.current)
    volume!("gone", removed_at: Time.current)
    expect([ found("db-1"), found("gone") ]).to all(eq({}))
    get found_path(q: "web")
    expect(Nokogiri::HTML(response.body).css("form, button, [data-turbo-method], [data-turbo-confirm]")).to be_empty
  end

  it "takes what is typed as text, whatever it is" do
    [ "%%", "__", "\\\\", "'; DROP", "a\0b", "x" * 5000 ].each { expect(found(_1)).to eq({}) }
    [ "", " d ", nil ].each { |short| expect([ found(short), response.body.include?("Nothing found") ]).to eq([ {}, false ]) }
    get found_path(q: { a: "db-1" })
    expect(response).to have_http_status(:ok)
    get found_path(q: "<b>web")
    expect(response.body).not_to include("<b>")
  end

  it "shows five of a kind, what the text begins first, and asks as many questions however many there are" do
    count = lambda do
      queries = 0
      seen = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| queries += 1 unless payload[:name].in?([ "SCHEMA", "TRANSACTION" ]) || payload[:cached] }
      get found_path(q: "web")
      queries
    ensure
      ActiveSupport::Notifications.unsubscribe(seen)
    end
    change!("web-1")
    count.call
    few = count.call
    overview_vm!("a-web", "shop")
    (2..12).each { |i| overview_vm!("web-#{i}", "shop", services: { "docker" => { "hostname" => "web#{i}.example.com" } }).then { change!(_1.name) } }
    expect(names("web")).to include("Instances" => %w[web-1 web-10 web-11 web-12 web-2])
    expect(count.call).to be <= few + 1
  end

  it "is a page without script, and the box is on every page but the ones signed out" do
    get search_path(q: "db-1")
    File.write(File.join(ENV["SEARCH_DUMPS"], "page.html"), response.body) if ENV["SEARCH_DUMPS"]
    page = Nokogiri::HTML(response.body)
    expect([ page.at_css("h1").text, page.at_css("#find_q")["value"], page.css("main .find-list a").size ]).to eq([ "Search", "db-1", 2 ])
    expect(page.at_css("header.finding")).to be_present
    get search_path
    expect(Nokogiri::HTML(response.body).at_css(".find-list")).to be_nil
    get instances_path
    expect(Nokogiri::HTML(response.body).at_css("header:not(.finding) form[role=search][action='/search'] input[type=search]")["value"]).to be_nil

    delete sign_out_path
    get found_path(q: "db-1")
    expect(response).to redirect_to(sign_in_path)
    follow_redirect!
    expect(response.body).not_to include("find-any")
  end
end
