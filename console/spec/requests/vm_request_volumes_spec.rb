require "rails_helper"

# Request instance's Volumes step (VOLUME-DISKS part 4, ADR 0017; mockup request-volumes.html): new volumes and
# unattached volumes of the tenant attached explicitly, in the instance's own change, formatted and mounted by cloud-init
# at first boot.
RSpec.describe "Request a VM: volumes", :signed_in, type: :request do
  let(:image) { { label: "debian13-2026-w47", ovf_path: "/rails/storage/images/debian13-2026-w47.ova" } }
  let!(:small) { InstanceType.create!(name: "Small", vcpus: 1, memory_gb: 2, disk_gb: 40) }

  def page = Nokogiri::HTML(response.body)

  def step = page.at_css("#volumes_step")

  def ask(button = nil, volumes: [], attach_ids: [], **values)
    form = { tenant: "orchard", name: "web-2", size: small.id.to_s, volumes: volumes.each_with_index.to_h { |row, i| [ i.to_s, row ] }, attach_ids: }.merge(values)
    post vm_request_path, params: { vm_request: form, **button.to_h }
  end

  def kept!(name, file, tenant: "orchard", **rest)
    Volume.create!(tenant:, address: "vsphere_virtual_disk.#{file}_#{name}", path: "volumes/#{file}/#{name}.vmdk", name:, volumes_file: file, observed_at: Time.current,
                   declared_gb: 20, recorded_gb: 20, real_gb: 20, **rest)
  end

  before do
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return(image)
    allow(VmRequest::Dns).to receive(:taken).and_return(nil)
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
    new_tenant!("orchard", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true)
    new_tenant!("quarry", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", state: "ready", interface_identifier: "opt10", root_written: true)
    cloudflare_checked!("example.net")
  end

  it "adds and removes rows and attaches the tenant's own unattached volumes, checking nothing until asked" do
    uploads = kept!("uploads", "web-old")
    kept!("cache", "web-old", tenant: "quarry") # another tenant's: never offered
    get new_vm_request_path(tenant: "orchard")
    expect(step.at_css("h2").text).to eq("3. Volumes")
    expect(page.at_css("#services_step_heading").text).to eq("4. Services")
    expect(step.css("#attach_pick option").map(&:text)).to eq([ "uploads · 20 GB · from web-old" ])
    ask({ add_volume: "1" }, fixed: "1")
    expect(response).to have_http_status(:ok)
    expect(step.css("input[name^='vm_request[volumes]']").map { _1["name"] }).to eq([ "vm_request[volumes][0][name]", "vm_request[volumes][0][size_gb]" ])
    expect(step.at_css("#vm_request_volumes_error")).to be_nil # an empty row asks for nothing
    ask({ add_volume: "1" }, volumes: [ { name: "data", size_gb: "100" } ])
    expect(step.css("li .v-mount").map(&:text)).to eq([ "/srv/data", "/srv/<name>" ])
    ask({ remove_volume: "0" }, volumes: [ { name: "data", size_gb: "100" }, { name: "logs", size_gb: "10" } ])
    expect(step.css("li input[name$='[name]']").map { _1["value"] }).to eq([ "logs" ])
    ask({ attach_volume: "1", attach_pick: uploads.id.to_s })
    row = step.at_css("#attach_row_#{uploads.id}")
    expect(row.text.squish).to include("uploads Attach", "Unattached, from web-old", "20 GB", "/srv/uploads")
    expect(row.at_css("input[type=hidden]")["value"]).to eq(uploads.id.to_s)
    expect(step.at_css("#no_attachable").text).to eq("No unattached volumes in orchard to attach.")
    ask({ detach_volume: uploads.id.to_s }, attach_ids: [ uploads.id ])
    expect(step.at_css("#attach_row_#{uploads.id}")).to be_nil
    expect(ChangeRequest.count).to eq(0)
  end

  it "creates new volumes and attaches kept ones in the instance's change, the volumes file they leave written in it too" do
    uploads = kept!("uploads", "web-old")
    media = kept!("media", "web-old", declared_gb: 5)
    scratch = kept!("scratch", "lab-3")
    ask(volumes: [ { name: "data", size_gb: "100" }, { name: "", size_gb: "" } ], attach_ids: [ uploads.id, scratch.id ])
    change = ChangeRequest.sole
    expect(change.title).to eq("Request web-2 in orchard and volumes data, scratch, uploads")
    expect(change.files.first["write"]).to include("disk_uuid" => true, "volumes" => [
      { "name" => "data", "size_gb" => 100, "path" => "volumes/web-2/data.vmdk", "unit" => 1 },
      { "name" => "scratch", "size_gb" => 20, "path" => "volumes/lab-3/scratch.vmdk", "unit" => 2 },
      { "name" => "uploads", "size_gb" => 20, "path" => "volumes/web-old/uploads.vmdk", "unit" => 3 }
    ])
    expect(change.files.drop(1)).to eq([ { "volumes" => { "name" => "lab-3", "volumes" => [], "attaches" => [ scratch.path ] } },
                                         { "volumes" => { "name" => "web-old", "volumes" => [ media.file_values ], "attaches" => [ uploads.path ] } } ])
    operations = change.file_operations
    expect(operations.map { [ _1, _2.is_a?(String) ? _2 : _2.path ] }).to eq([ [ :write, "tf-config/tenants/orchard/instance_web-2.tf" ], [ :delete, "tf-config/tenants/orchard/volumes_lab-3.tf" ],
                                                                                [ :write, "tf-config/tenants/orchard/volumes_web-old.tf" ] ])
    content = operations.first.last.content
    # cloud-init formats and mounts them at first boot (VOLUME-DISKS part 2), each at its unit.
    expect(content).to include("module \"web-2_cloud_init\"", "volumes = {")
    expect(content).to match(/data\s+= 1\n/)
    expect(content).to include('resource "vsphere_virtual_disk" "web-2_data"')
    expect(content).to include('resource "vsphere_virtual_disk" "web-old_uploads"') # moved here from volumes_web-old.tf, its address unchanged
    expect(change.needs_power_off).to be(false) # disk UUIDs from its creation: nothing powers off
  end

  it "checks new volumes as Add does and attached ones as Attach does" do
    other = kept!("cache", "web-old", tenant: "quarry")
    Volume.create!(tenant: "quarry", address: "vsphere_virtual_disk.web-2_taken", path: "volumes/web-2/taken.vmdk", name: "taken", instance_name: "x", attached_to: "x", observed_at: Time.current, declared_gb: 1)
    {
      [ { name: "Data", size_gb: "1" } ] => "Volumes Data: use 1 to 12 lowercase letters, digits and hyphens, starting with a letter",
      [ { name: "averylongname", size_gb: "1" } ] => "Volumes averylongname: use 1 to 12",
      [ { name: "data", size_gb: "0" } ] => "Volumes data: use a whole number of GB from 1 to 65,536",
      [ { name: "", size_gb: "5" } ] => "Volumes a new volume: use 1 to 12",
      [ { name: "data", size_gb: "1" }, { name: "data", size_gb: "2" } ] => "Volumes has two volumes named data: a name is used once on an instance",
      [ { name: "taken", size_gb: "1" } ] => "Volumes taken: volumes/web-2/taken.vmdk is already a volume; choose another name"
    }.each do |rows, words|
      ask({ check: "1" }, volumes: rows)
      expect(step.at_css("#vm_request_volumes_error").text).to include(words), words
    end
    one_more = kept!("one", "lab-1")
    ask({ check: "1" }, volumes: Array.new(15) { |i| { name: "v#{i}", size_gb: "1" } }, attach_ids: [ one_more.id ]) # rows past 14 aren't read
    expect(step.css("li input[name$='[name]']").size).to eq(14)
    expect(step.at_css("#vm_request_volumes_error").text).to include("Volumes can be 14 at most: an instance has that many SCSI units for them")
    ask({ check: "1" }, attach_ids: [ other.id ])
    expect(step.at_css("#vm_request_volumes_error").text).to include("Volumes can attach only unattached volumes of orchard: refresh, then choose again")
    unsized = kept!("unsized", "web-old", declared_gb: nil)
    ask({ check: "1" }, attach_ids: [ unsized.id ])
    expect(step.at_css("#vm_request_volumes_error").text).to include("can't attach unsized yet")
    held = kept!("held", "lab-9")
    open = ChangeRequest.create!(root: "orchard", title: "Delete", kind: "volume_delete", state: "waiting_for_approval", volume_path: held.path,
                                 files: [ { "volumes" => { "name" => "lab-9", "volumes" => [] } } ], **ChangeRequest.requested_by(operator))
    ask({ check: "1" }, attach_ids: [ held.id ])
    expect(step.at_css("#vm_request_volumes_error").text).to include("can't attach held: change ##{open.id} changes volumes_lab-9.tf; finish it first")
    expect(ChangeRequest.where(kind: "request")).to be_empty
  end

  # The name of a retired instance whose volumes are kept is refused (VOLUME-DISKS part 2), unless the request attaches
  # every one of them: then its change deletes volumes_<name>.tf, and nothing of the name is kept any more.
  it "takes a retired instance's name only when it attaches every volume kept under it" do
    data = kept!("data", "web-2")
    logs = kept!("logs", "web-2")
    ask({ check: "1" }, attach_ids: [ data.id ])
    expect(page.at_css("#vm_request_name_error").text).to include("web-2's volumes are still kept in tenant orchard (volumes_web-2.tf): attach them all in step 3")
    ask(attach_ids: [ data.id, logs.id ], volumes: [ { name: "extra", size_gb: "3" } ])
    change = ChangeRequest.sole
    expect(change.files.first.dig("write", "volumes").map { _1["path"] }).to eq(%w[volumes/web-2/extra.vmdk volumes/web-2/data.vmdk volumes/web-2/logs.vmdk])
    expect(change.file_operations.last).to eq([ :delete, "tf-config/tenants/orchard/volumes_web-2.tf" ])
    change.update!(state: "rejected")
    kept!("data", "web-2", tenant: "quarry", address: "vsphere_virtual_disk.web-2_data2") # the name kept in another root too
    ask({ check: "1" }, attach_ids: [ data.id, logs.id ])
    expect(page.at_css("#vm_request_name_error").text).to include("web-2's volumes are still kept in tenant quarry")
  end

  it "gives units past the controller's own 7 once six are taken" do
    ask(volumes: Array.new(8) { |i| { name: "v#{i}", size_gb: "1" } })
    expect(ChangeRequest.sole.files.first.dig("write", "volumes").map { _1["unit"] }).to eq([ 1, 2, 3, 4, 5, 6, 8, 9 ])
  end

  it "attaches only the tenant's own, refusing one attached before the tenant was switched, and offers none whose file another change has open" do
    uploads = kept!("uploads", "web-old")
    held = kept!("held", "lab-9")
    ChangeRequest.create!(root: "orchard", title: "Delete", kind: "volume_delete", state: "waiting_for_approval", volume_path: held.path,
                          files: [ { "volumes" => { "name" => "lab-9", "volumes" => [] } } ], **ChangeRequest.requested_by(operator))
    get new_vm_request_path(tenant: "orchard")
    expect(step.css("#attach_pick option").map(&:text)).to eq([ "uploads · 20 GB · from web-old" ])
    ask({ check: "1" }, tenant: "quarry", attach_ids: [ uploads.id ])
    expect(step.at_css("#vm_request_volumes_error").text).to include("Volumes can attach only unattached volumes of quarry: refresh, then choose again")
    expect(step.at_css("#attach_row_#{uploads.id}")).to be_nil
  end

  it "presses Check on Enter, never a row's button, and ignores a Remove of a row it doesn't have" do
    ask({ add_volume: "1" }, volumes: [ { name: "data", size_gb: "1" } ])
    first = page.at_css("form[action='#{vm_request_path}']").css("button[type=submit]").first
    expect([ first["name"], first["value"], first["id"] ]).to eq([ "check", "1", "enter_checks" ])
    ask({ remove_volume: "5" }, volumes: [ { name: "data", size_gb: "1" } ])
    expect(step.css("li input[name$='[name]']").map { _1["value"] }).to eq([ "data" ])
    ask({ remove_volume: "-1" }, volumes: [ { name: "data", size_gb: "1" } ])
    expect(step.css("li input[name$='[name]']").map { _1["value"] }).to eq([ "data" ])
    ask({ add_volume: "1" }, volumes: Array.new(14) { |i| { name: "v#{i}", size_gb: "1" } })
    expect(step.css("li input[name$='[name]']").size).to eq(14)
  end

  # VOLUME-ROLES: the Services step places each path on one of step 3's volumes, or leaves it on the system disk.
  it "places services' paths on the step's volumes, and only on them" do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "c" * 40)
    ServiceSecret.put!(name: "WEB_APP_DB", value: "the database password", actor: operator)
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "opsuser" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }
    uploads = kept!("uploads", "web-old")
    services = ->(placed) { { selected: { postgres: "1" }, inputs: { postgres: { app_user: "web_app", app_databases: "web_app_production", app_password: "WEB_APP_DB", data_volume: placed }, docker: { data_root_volume: "" } },
                              backups: { choice: "none" } } }
    ask({ check: "1" }, volumes: [ { name: "data", size_gb: "100" } ], attach_ids: [ uploads.id ], services: services.("data"))
    postgres = page.at_css("#vm_request_inputs_postgres_data_volume")
    expect(postgres.css("option").map(&:text)).to eq([ "System disk", "data", "uploads" ])
    expect(postgres.at_css("option[selected]").text).to eq("data")
    expect(page.at_css("#vm_request_inputs_postgres_data_volume_path").text).to eq("/srv/data/postgresql/17")
    expect(page.at_css("label[for=vm_request_inputs_docker_data_root_volume]").text).to eq("Data root")
    ask({ check: "1" }, volumes: [ { name: "data", size_gb: "100" } ], services: services.("logs"))
    expect(page.at_css("#vm_request_services_error").text).to include("can't put PostgreSQL data directory on logs: it isn't one of the instance's volumes in step 3")
    ask(volumes: [ { name: "data", size_gb: "100" } ], services: services.("data"))
    expect(ChangeRequest.sole.files.second.dig("services", "services", "postgres", "data_volume")).to eq("data")
    ChangeRequest.sole.update!(state: "rejected")
    ask({ check: "1" }, name: "web-3")
    expect(page.css("[data-controller=placement]")).to be_empty # no volumes in step 3: no placement
  end

  it "shows an open request's attached volumes as attaching on Disks" do
    uploads = kept!("uploads", "web-old")
    ask(attach_ids: [ uploads.id ])
    change = ChangeRequest.sole
    get disks_path
    row = page.at_css("#volume_#{uploads.id}")
    expect(row.at_css(".c-disk").text).to include("Attaching")
    expect(row.at_css(".c-act a")["href"]).to eq(change_request_path(change))
  end
end
