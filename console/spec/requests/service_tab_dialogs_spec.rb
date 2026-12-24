require "rails_helper"

# Every dialog of an instance's service tabs is drawn under the page, not in it (NEW-LOOK): .tl's rules for headings,
# cards and small print would change it.
RSpec.describe "Service tabs' dialogs", :signed_in, type: :request do
  let(:tenant) { new_tenant!("shop", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true) }
  let(:web) { Instance.create!(tenant: tenant.key, name: "web-1", address: "module.web-1", in_git: true, in_state: true, power_state: "on", family: "debian13", observed_at: Time.current) }
  let(:services) { { "docker" => {}, "postgres" => { "app_user" => "shop", "app_databases" => %w[shop_production], "app_password" => { "secret" => "SHOP_DB" } },
                     "backup_agent" => { "method" => "pg_dump", "databases" => %w[shop_production], "interval" => "daily", "at" => "02:00" }, "plausible" => { "hostname" => "stats.example.net" }, "fleet_agent" => { "version" => "0.2.0" } } }

  before do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "c" * 40)
    InstanceService.create!(tenant: web.tenant, name: web.name, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)
  end

  def expect_dialog(**query)
    get instance_path(web, **query)
    page = Nokogiri::HTML(response.body)
    expect(page.css("main dialog").size).to eq(1), "#{query} drew no dialog"
    expect(page.css(".tl dialog")).to be_empty, "#{query} drew its dialog in the page"
  end

  it "opens each under the page" do
    [ { tab: "services", install: "github_runner" }, { tab: "services", install: "cloudflare_access" }, { tab: "services", remove: "fleet_agent" },
      { tab: "plausible", edit: "plausible" }, { tab: "plausible", remove: "plausible" }, { tab: "docker", remove: "docker" } ].each { expect_dialog(**_1) }
  end

  it "opens Docker's and PostgreSQL's under it too" do
    docker_access!
    docker_read!("web-1", tenant: web.tenant)
    [ { dialog: "restart" }, { dialog: "restart", container: "postgres" }, { dialog: "images" }, { dialog: "container", container: "postgres" }, { dialog: "logs", container: "postgres" } ]
      .each { expect_dialog(tab: "docker", **_1) }
    [ { dialog: "restore" }, { dialog: "backup_settings" }, { dialog: "restore_test" }, { edit: "postgres" }, { remove: "postgres" } ].each { expect_dialog(tab: "postgres", **_1) }
  end

  it "opens the runner's, the tunnel's and Cloudflare Access's under it too" do
    InstanceService.find_by!(name: "web-1").update!(services: { "github_runner" => { "target" => "org:example-org", "runners" => 1, "labels" => %w[deploy], "user" => "runner" },
                                                                "cloudflare_tunnel" => { "tunnel_name" => "shop", "routes" => [ { "hostname" => "app.example.net", "vm" => "web-1", "port" => 443, "scheme" => "https" } ] } })
    [ { edit: "github_runner" }, { restart: "runner" }, { remove: "github_runner" } ].each { expect_dialog(tab: "github_runner", **_1) }
    [ { route: "add" }, { route: "edit", hostname: "app.example.net" }, { route: "remove", hostname: "app.example.net" } ].each { expect_dialog(tab: "cloudflare_tunnel", **_1) }

    AccessAllowList.create!(name: "owner-only").members.create!(email: "jane@example.com")
    host = { "hostname" => "app.example.net", "allow" => "owner-only", "session" => "24h", "bypass" => [ "/up" ] }
    ChangeRequest.create!(root: "shop", title: "Cloudflare Access on web-1", kind: "access_control", state: "applied", merge_sha: "d" * 40, merged_at: Time.current,
                          files: [ { "access_control" => { "tenant" => web.tenant, "name" => "web-1", "hostnames" => [ host ] } } ], **ChangeRequest.requested_by(operator))
    [ { dialog: "protect" }, { dialog: "new_list" }, { dialog: "list", list: "owner-only" }, { dialog: "last", list: "owner-only" }, { dialog: "policy", hostname: "app.example.net" },
      { dialog: "bypass", hostname: "app.example.net" }, { dialog: "unbypass", hostname: "app.example.net", path: "/up" }, { dialog: "unprotect", hostname: "app.example.net" } ]
      .each { expect_dialog(tab: "cloudflare_access", **_1) }
  end
end
