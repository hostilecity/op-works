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
end
