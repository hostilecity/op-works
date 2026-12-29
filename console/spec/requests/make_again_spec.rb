require "rails_helper"

# A change that failed with nothing to try again (QA-POLISH): its page leads to the form it came from, filled in.
RSpec.describe "Making a failed change again", :signed_in, type: :request do
  WRITE = { "name" => "web-1", "network" => "tenant", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian12_64Guest", "dns_zone" => "example.net", "dns_name" => "web-1", "disk_uuid" => true }.freeze

  let!(:shop) { new_tenant!("shop", posture: "public", root_written: true) }
  let!(:web) { Instance.create!(tenant: "shop", name: "web-1", address: "module.web-1", in_git: true, in_state: true, power_state: "on", num_cpus: 2, memory_mb: 4096, disk_gb: 40, observed_at: Time.current) }

  before { StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40) }

  def page = Nokogiri::HTML(response.body)

  def failed!(kind, title: "A change", root: "shop", files: [ { "write" => WRITE } ], **rest)
    ChangeRequest.new(kind:, title:, root:, files:, state: "failed", failure: "GitHub wouldn't open the pull request (HTTP 422)", **ChangeRequest.requested_by(operator), **rest).tap do |change|
      change.target_path ||= "tf-config/tenants/shop/instance_web-1.tf"
      change.save!(validate: false)
    end
  end

  def way(change)
    get change_request_path(change)
    page.at_css("#make_again")&.then { _1["href"] || _1["action"] }
  end

  def volume!(name, on: nil) = Volume.create!(tenant: "shop", address: "vsphere_virtual_disk.#{name}", name:, path: "volumes/web-1/#{name}.vmdk", volumes_file: ("old-1" unless on), instance_name: on, attached_to: on, declared_gb: 20, observed_at: Time.current)

  it "opens the dialog each kind came from, or says so in words where there is none" do
    expect(way(failed!("resize", title: "Resize web-1"))).to eq(instance_path(web, tab: "settings", dialog: "resize"))
    expect(page.at_css("#change_notice .now").text).to eq("Nothing was done.")
    expect(way(failed!("resize", title: "Grow web-1's system disk"))).to eq(instance_path(web, tab: "disks", dialog: "grow"))
    expect(way(failed!("retire"))).to eq(instance_path(web, tab: "settings", dialog: "retire"))
    expect(way(failed!("volume_add"))).to eq(instance_path(web, tab: "disks", dialog: "add"))
    expect(way(failed!("volume_attach"))).to eq(instance_path(web, tab: "disks", dialog: "attach"))
    expect(way(failed!("services", files: [ { "services" => { "name" => "web-1", "services" => {} } } ]))).to eq(instance_path(web, tab: "services"))
    expect(way(failed!("access_control", files: [ { "delete" => "tf-config/tenants/shop/access_control_web-1.tf" } ]))).to eq(instance_path(web, tab: "cloudflare_access"))
    expect(way(failed!("access", root: "network", files: [ { "tenant_access" => { "tenant" => "shop", "state" => { "tenant" => "shop", "vms" => {}, "rules" => [], "egress" => [] } } } ]))).to eq(tenant_path("shop", tab: "access"))

    loose, held = volume!("loose"), volume!("held", on: "web-1")
    expect(way(failed!("volume_grow", volume_path: loose.path))).to eq(disks_path(grow_volume: loose.id))
    expect(way(failed!("volume_grow", volume_path: held.path))).to eq(instance_path(web, tab: "disks", dialog: "grow", volume: held.id))
    expect(way(failed!("volume_delete", volume_path: held.path))).to eq(instance_path(web, tab: "disks"))
    expect(way(failed!("volume_delete", volume_path: "volumes/gone/x.vmdk"))).to be_nil
    held.update!(instance_name: "gone")
    expect(way(failed!("volume_grow", volume_path: held.path))).to be_nil

    web.update!(removed_at: Time.current)
    expect(way(failed!("resize", title: "Resize web-1"))).to be_nil
    expect(page.at_css("#change_notice .now").text).to eq("Nothing was done. Make the change again.")
  end

  it "comes second to what must be put back first" do
    change = failed!("resize", title: "Resize web-1", put_back_root: "shop")
    expect(way(change)).to eq(instance_path(web, tab: "settings", dialog: "resize"))
    expect(page.css("#change_notice .chg-line a").map { [ _1.text, _1["class"] ] }.first(2)).to eq([ [ "See what changed", "btn" ], [ "Make it again", "btn-outline" ] ])
    expect(page.at_css("#change_notice .why").text).to eq("Put it back first, then make the change again.")
    expect(way(failed!("put_back", files: [ { "put_back" => { "name" => "web-1" } } ], target_path: "put_back/shop"))).to be_nil
  end

  it "has what was asked for in the dialog it opens" do
    failed!("request", title: "Request web-1", files: [ { "write" => { **WRITE, "disk_label" => "disk0" } } ]).update_columns(state: "applied", merge_sha: "c" * 40, merged_at: 1.day.ago)
    get way(failed!("resize", title: "Resize web-1", files: [ { "write" => { **WRITE, "disk_label" => "disk0", "num_cpus" => 6, "memory_mb" => 12_288 } } ]))
    expect(page.css("#resize_dialog input[type=number]").pluck("value")).to eq(%w[6 12])
  end

  it "opens Move with the tenant it was to go to" do
    new_tenant!("media", root_written: true)
    move = failed!("move", root: "media", source_root: "shop", target_path: "tf-config/tenants/media/instance_web-1.tf")
    get tenants_path # any page: the way is asked of its helpers, since a move's own page wants a whole move
    expect(controller.helpers.make_again(move)).to eq([ instance_path(web, tab: "settings", dialog: "move", move_target: "media"), :get ])
  end

  it "opens Add a rail with the rail (RAILS-ADD-DROP)" do
    shop = railed_tenant!("solo", "protected")
    state_bucket!(actor: operator)
    change = RailAddition.new(tenant: shop, posture: "private").submit!(actor: operator)
    change.failed!(from: "proposing", message: "x")
    expect(shop.reload.postures).to eq(%w[protected])
    get change_request_path(change)
    link = page.at_css("a[href*='dialog=add_rail']") or raise page.at_css("main").text.squish
    get link["href"]
    expect(page.at_css("#add_rail_dialog input[checked]")["value"]).to eq("private")
  end

  it "opens Create tenant with the name and the posture" do
    change = failed!("tenant", root: "network", title: "Create tenant media (private)", files: [ { "tenants" => { "tenant" => "media", "step" => "create", "entries" => [] } } ])
    get way(change)
    expect(page.at_css("#tenant_request_name")["value"]).to eq("media")
    expect(page.at_css("input[name='tenant_request[postures][]'][checked]")["value"]).to eq("private")
  end

  it "fills in Request instance as it was, on Review, and requests nothing" do
    kept = volume!("uploads")
    volumes = [ { "name" => "data", "size_gb" => 30, "unit" => 1, "path" => "volumes/web-2/data.vmdk" }, { "name" => "uploads", "size_gb" => 20, "unit" => 2, "path" => kept.path } ]
    services = { "docker" => {}, "postgres" => { "app_user" => "shop", "app_databases" => %w[shop shop_queue], "app_password" => { "secret" => "SHOP_DB_PASSWORD" }, "data_volume" => "data" },
                 "backup_agent" => { "method" => "pg_dump", "databases" => %w[shop], "interval" => "weekly", "at" => "03:00" } }
    change = failed!("request", title: "Request web-2", files: [ { "write" => { **WRITE, "name" => "web-2", "dns_name" => "web-2", "volumes" => volumes } },
                                                                 { "services" => { "name" => "web-2", "services" => services } } ])
    expect { post way(change) }.to change(InstanceDraft, :count).by(1)
    draft = InstanceDraft.last
    expect(response).to redirect_to(vm_request_step_path(draft, "review"))
    expect(draft.form.slice("tenant", "name", "dns_zone", "size", "vcpus", "memory_gb", "disk_gb")).to eq("tenant" => "shop", "name" => "web-2", "dns_zone" => "example.net", "size" => "custom", "vcpus" => "2", "memory_gb" => "4", "disk_gb" => "40")
    expect(draft.rows.map { _1.slice("name", "size_gb", "volume_id") }).to eq([ { "name" => "data", "size_gb" => "30" }, { "name" => "uploads", "volume_id" => kept.id } ])
    expect(draft.form["inputs"]["postgres"]).to include("app_user" => "shop", "app_databases" => "shop, shop_queue", "app_password" => "SHOP_DB_PASSWORD")
    expect(draft.form["disks"]["postgres"]).to eq("data_volume" => { "on" => "row", "row" => draft.rows.first["id"] })
    # Its zone too, UTC for one without (LOCAL-TIME): it doesn't become the zone of whoever makes it again.
    expect(draft.form["backups"]).to eq("choice" => "pg_dump:weekly", "at" => "03:00", "zone" => "UTC")
    zoned = change.files.deep_dup.tap { |files| files.find { _1.key?("services") }["services"]["services"]["backup_agent"]["zone"] = "America/New_York" }
    expect(InstanceDraft.asked_by(change.tap { _1.files = zoned }).dig("services", "backups", "zone")).to eq("America/New_York")

    get response.location
    expect(page.at_css("#review_gone")).to be_nil

    change.update_columns(state: "applied")
    post vm_request_path(again: change.id)
    expect(response).to have_http_status(:not_found)
  end

  def request!(*volumes, services: nil)
    files = [ { "write" => { **WRITE, "name" => "web-2", "dns_name" => "web-2", "volumes" => volumes } } ]
    files << { "services" => { "name" => "web-2", "services" => services } } if services
    failed!("request", title: "Request web-2", files:, target_path: "tf-config/tenants/shop/instance_web-2.tf")
  end

  def again!(change)
    post vm_request_path(again: change.id)
    follow_redirect!
    InstanceDraft.order(:created_at).last
  end

  it "says on Review which volumes are gone, until Volumes is saved, and asks again where what was on one goes" do
    Integration.for("vm_access").update!(settings: { user: "engineer" }, credential_box: "box", credential_set_at: Time.current)
    services = { "docker" => {}, "postgres" => { "app_user" => "shop", "app_databases" => %w[shop], "app_password" => { "secret" => "SHOP_DB_PASSWORD" }, "data_volume" => "uploads" } }
    draft = again!(request!({ "name" => "uploads", "size_gb" => 20, "unit" => 1, "path" => "volumes/web-old/uploads.vmdk" }, services:))
    expect(page.at_css("#review_gone").text).to eq("uploads is gone, so it isn’t attached.")
    expect(page.at_css("#review_volumes .hint").text).to eq("None")
    expect(draft.form["disks"]["postgres"]).to eq("data_volume" => { "on" => "gone", "name" => "" })
    expect(page.at_css("#review_services_error").text).to include("Choose again")
    post vm_request_step_path(draft, "volumes"), params: { vm_request: { rows: {} }, revision: draft.revision }
    get vm_request_step_path(draft, "review")
    expect(page.at_css("#review_gone")).to be_nil

    again!(request!({ "name" => "a", "size_gb" => 1, "unit" => 1, "path" => "volumes/web-old/a.vmdk" }, { "name" => "b", "size_gb" => 1, "unit" => 2, "path" => "volumes/web-old/b.vmdk" }))
    expect(page.at_css("#review_gone").text).to eq("a and b are gone, so they aren’t attached.")
  end

  it "attaches the volumes a retired instance of its name left, as it did" do
    kept = Volume.create!(tenant: "shop", address: "vsphere_virtual_disk.web-2_data", name: "data", path: "volumes/web-2/data.vmdk", volumes_file: "web-2", declared_gb: 30, observed_at: Time.current)
    draft = again!(request!({ "name" => "data", "size_gb" => 30, "unit" => 1, "path" => kept.path }))
    expect(draft.rows.map { _1.slice("name", "size_gb", "volume_id") }).to eq([ { "name" => "data", "volume_id" => kept.id } ])
    expect(page.at_css("#review_volumes_error")).to be_nil
    expect(page.at_css("#review_volumes dd").text).to start_with("30 GB, from web-2")
  end

  it "leads to the Services tab once, after a Check and approve that failed" do
    check = failed!("services", files: [ { "services" => { "name" => "web-1", "services" => {}, "main" => true } } ])
    expect(way(check)).to be_nil
    expect(page.css("#change_notice a").map(&:text)).to eq([ "web-1's Services tab" ])
  end

  it "asks for another tenant when the request's is gone" do
    change = request!
    change.update_columns(files: [ { "write" => change.files.first["write"].merge("image_ovf" => family_image!("debian13").ova_path) } ])
    web.update!(removed_at: Time.current)
    shop.destroy!
    draft = again!(change)
    expect(response).to have_http_status(:ok)
    expect(page.at_css("#review_instance").text.squish).to include("Tenant shop was deleted. Choose another tenant", "web-2.example.net", "2 vCPU, 4 GB memory", "Debian 13 2026-w51")
    get vm_request_step_path(draft, "instance")
    expect(page.at_css("#vm_request_tenant option[selected], #vm_request_tenant option").text).to eq("Choose a tenant")
    expect(page.at_css("#vm_request_name")["value"]).to eq("web-2")
  end
end
