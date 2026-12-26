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

  it "opens Create tenant with the name and the posture" do
    change = failed!("tenant", root: "network", title: "Create tenant media (private)", files: [ { "tenants" => { "tenant" => "media", "step" => "create", "entries" => [] } } ])
    get way(change)
    expect(page.at_css("#tenant_request_name")["value"]).to eq("media")
    expect(page.at_css("input[name='tenant_request[posture]'][checked]")["value"]).to eq("private")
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
    expect(draft.form["backups"]).to eq("choice" => "pg_dump:weekly", "at" => "03:00")

    change.update_columns(state: "applied")
    post vm_request_path(again: change.id)
    expect(response).to have_http_status(:not_found)
  end
end
