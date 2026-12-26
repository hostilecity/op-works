require "rails_helper"

# What the QA of 2026-12-26 found unfinished (QA-POLISH), as pages have it; what only a browser shows is spec/system/polish_spec.rb.
RSpec.describe "Small things on pages", :signed_in, type: :request do
  let!(:shop) { new_tenant!("shop", posture: "public", root_written: true) }
  let!(:db) { Instance.create!(tenant: "shop", name: "db-1", address: "module.db-1", in_git: true, in_state: true, power_state: "on", num_cpus: 2, memory_mb: 4096, disk_gb: 40, observed_at: Time.current) }

  before do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.create!(tenant: "shop", name: "db-1", state: "generated", commit_sha: "a" * 40, synced_at: Time.current,
                            services: { "docker" => {}, "postgres" => { "app_user" => "shop", "app_databases" => %w[shop_production] },
                                        "backup_agent" => { "method" => "pg_dump", "databases" => %w[shop_production], "interval" => "daily", "at" => "02:00" } })
  end

  def page = Nokogiri::HTML(response.body)

  def services_change!
    ChangeRequest.new(root: "shop", title: "Change db-1's services", kind: "services", state: "waiting_for_approval", files: [ { "services" => { "name" => "db-1", "services" => InstanceService.for(db).services } } ],
                      target_path: Generated::Writer.path_for("shop", "db-1").sub(/\.tf\z/, ".services.yml"), **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) }
  end

  it "counts the integrations set up, on their own tab alone" do
    get integrations_path
    expect(page.at_css("h1 + p").text).to eq("0 of 9 set up")
    [ sizes_path, service_secrets_path ].each do |path|
      get path
      expect(page.at_css("h1 + p")).to be_nil
    end
  end

  it "says once on PostgreSQL's tab that a change is open, with Edit off" do
    get instance_path(db, tab: "postgres")
    expect(page.css("#pg_backup_settings, #edit_postgres").map(&:name)).to eq(%w[a a])
    change = services_change!
    get instance_path(db, tab: "postgres")
    expect(page.at_css("main").text.scan("Change ##{change.id} for db-1's services is still open.").size).to eq(1)
    expect(page.css("#pg_backup_settings, #edit_postgres").map { [ _1.name, _1["disabled"], _1["aria-describedby"] ] }).to eq([ [ "button", "disabled", "pg_backups_refused" ] ] * 2)
    expect(page.at_css("#pg_backups_refused a")["href"]).to eq(change_request_path(change))
  end

  it "asks nothing of the other tenants on PostgreSQL's tab, so more tenants are no more queries" do
    count = lambda do
      queries = 0
      seen = ->(*, payload) { queries += 1 unless payload[:cached] || payload[:name] == "SCHEMA" }
      ActiveSupport::Notifications.subscribed(seen, "sql.active_record") { get instance_path(db, tab: "postgres") }
      queries
    end
    count.call
    before = count.call
    3.times { |i| new_tenant!("more-#{i}", root_written: true) }
    expect(count.call).to eq(before)
  end

  it "gives every dialog's title the same look, with no icon" do
    [ { install: "fleet_agent", tab: "services" }, { edit: "postgres", tab: "postgres" }, { remove: "docker", tab: "docker" }, { dialog: "restore", tab: "postgres" } ].each do |asked|
      get instance_path(db, **asked)
      expect(page.at_css("dialog .svc-dh h2")).to be_present, asked.inspect
      expect(page.css("dialog .svc-dh .svc-ico")).to be_empty, asked.inspect
    end
  end
end
