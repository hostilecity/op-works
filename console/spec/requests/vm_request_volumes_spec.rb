require "rails_helper"

# Request instance's Volumes step (VOLUME-DISKS part 4, ADR 0017; REQUEST-STEPS, mockups request-steps-volumes*.html): new
# volumes and unattached volumes of the tenant attached explicitly, in the instance's own change, formatted and mounted by
# cloud-init at first boot; and the disk of each service that stores data (VOLUME-ROLES).
RSpec.describe "Request instance: volumes", :request_steps, :signed_in, type: :request do
  let(:image) { { label: "debian13-2026-w47", ovf_path: "/rails/storage/images/debian13-2026-w47.ova" } }
  let!(:small) { InstanceType.create!(name: "Small", vcpus: 1, memory_gb: 2, disk_gb: 40) }

  let(:defaults) { { family: "debian13", tenant: "orchard", name: "web-2", size: small.id.to_s } }

  # The Volumes step, sent these new rows and attached volumes, or one of its buttons.
  def volumes(*rows, attach: [], button: {}) = press("volumes", volume_rows(*rows, *attach.map { { volume_id: _1.id.to_s } }), button:)

  def names = page.css(".rs-row input[name$='[name]']").map { _1["value"] }

  def problems(css = ".rs-sec") = page.css("#{css} .field-error > span").map { _1.text.squish }

  def kept!(name, file, tenant: "orchard", **rest)
    Volume.create!(tenant:, address: "vsphere_virtual_disk.#{file}_#{name}", path: "volumes/#{file}/#{name}.vmdk", name:, volumes_file: file, observed_at: Time.current,
                   declared_gb: 20, recorded_gb: 20, real_gb: 20, **rest)
  end

  before do
    vm_access!
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return(image)
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
    new_tenant!("orchard", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", state: "ready", interface_identifier: "opt9", root_written: true)
    new_tenant!("quarry", posture: "public", vlan_id: 2801, subnet: "10.28.192.0/28", state: "ready", interface_identifier: "opt10", root_written: true)
    cloudflare_checked!("example.net")
  end

  it "adds and removes rows and attaches the tenant's own unattached volumes, checking nothing until Continue" do
    uploads = kept!("uploads", "web-old")
    kept!("cache", "web-old", tenant: "quarry") # another tenant's: never offered
    press("instance", defaults)
    follow
    expect(page.at_css("#continue").text).to eq("Skip")
    expect(page.css("#attach_pick option").map(&:text)).to eq([ "uploads · 20 GB · from web-old" ])
    volumes(button: { add_volume: "1" })
    follow
    expect(page.css(".rs-row input").map { _1["name"] }).to eq([ "vm_request[rows][1][name]", "vm_request[rows][1][size_gb]" ])
    expect(problems).to be_empty # an empty row asks for nothing
    expect(page.at_css("#continue").text).to eq("Continue")
    press("volumes", { rows: { "1" => { name: "data", size_gb: "100" } } }, button: { add_volume: "1" })
    follow
    expect(page.css(".rs-row .mount").map(&:text)).to eq([ "/srv/data", "" ])
    press("volumes", { rows: { "1" => { name: "data", size_gb: "100" }, "2" => { name: "logs", size_gb: "10" } } }, button: { remove_volume: "1" })
    follow
    expect(names).to eq([ "logs" ])
    press("volumes", { rows: { "2" => { name: "logs", size_gb: "10" } } }, button: { attach_volume: "1", attach_pick: uploads.id.to_s })
    follow
    row = page.at_css("#volume_3")
    expect(row.text.squish).to include("uploadsFrom web-old, with its data", "20 GB", "/srv/uploads")
    expect(row.at_css("input[type=hidden]")["value"]).to eq(uploads.id.to_s)
    expect(page.at_css("#attach_pick")).to be_nil # none left to attach
    press("volumes", { rows: { "3" => { volume_id: uploads.id.to_s } } }, button: { remove_volume: "3" })
    follow
    expect(page.css(".rs-row")).to be_empty
    expect(ChangeRequest.count).to eq(0)
  end

  it "creates new volumes and attaches kept ones in the instance's change, the volumes file they leave written in it too" do
    uploads = kept!("uploads", "web-old")
    media = kept!("media", "web-old", declared_gb: 5)
    scratch = kept!("scratch", "lab-3")
    ask(volumes: volume_rows({ name: "data", size_gb: "100" }, { name: "", size_gb: "" }, { volume_id: uploads.id }, { volume_id: scratch.id }))
    change = ChangeRequest.sole
    expect(change.title).to eq("Request web-2 in orchard and volumes data, scratch, uploads")
    expect(change.files.first["write"]).to include("disk_uuid" => true, "volumes" => [
      { "name" => "data", "size_gb" => 100, "path" => "volumes/web-2/data.vmdk", "create_directories" => false, "unit" => 1 },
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

  # The instance's 40 GB, its new volumes, and the 60 GB of volumes there already (QA-VOLUME-CAPACITY, FR-2.1).
  it "is refused when its disk and volumes together pass the host's total, and asks past 80% of it, for that much alone" do
    uploads = kept!("uploads", "web-old", recorded_gb: 60)
    kept = { volume_id: uploads.id.to_s }
    ask(volumes: volume_rows({ name: "data", size_gb: "300" }, { name: "logs", size_gb: "101" }, kept))
    expect(response.request.path).to end_with("/volumes")
    expect(problems("")).to include("Disk would need 501 GB. The host has 500 GB.")
    expect(page.at_css("#vm_request_warning")).to be_nil
    ask(volumes: volume_rows({ name: "data", size_gb: "300" }, { name: "logs", size_gb: "100" }, kept))
    expect(page.at_css("#vm_request_warning").text.squish).to eq("Disk would reach 500 of 500 GB (100%). Go ahead anyway")
    expect(page.at_css("#vm_request_accept_warning")["checked"]).to be_nil
    rows = [ { name: "data", size_gb: "300" }, { name: "logs", size_gb: "100" }, kept ]
    press("volumes", volume_rows(*rows).merge(accept_warning: "1"))
    expect(response.location).to end_with("/services")
    open_step("volumes")
    expect(page.at_css("#vm_request_accept_warning")["checked"]).to be_present
    press("instance", { **defaults, size: "custom", vcpus: "1", memory_gb: "2", disk_gb: "39" }) # another total than the one said yes to
    open_step("volumes")
    expect(page.at_css("#vm_request_accept_warning")["checked"]).to be_nil
    expect(ChangeRequest.count).to eq(0)
    ask(volumes: volume_rows(*rows).merge(accept_warning: "1"))
    expect(ChangeRequest.sole.title).to eq("Request web-2 in orchard and volumes data, logs, uploads")
  end

  it "adds nothing to the host's disk for a volume it attaches" do
    uploads = kept!("uploads", "web-old", recorded_gb: 350)
    ask(volumes: volume_rows({ volume_id: uploads.id }))
    expect(ChangeRequest.count).to eq(1)
  end

  it "checks new volumes as Add does and attached ones as Attach does, each on its row" do
    other = kept!("cache", "web-old", tenant: "quarry")
    Volume.create!(tenant: "quarry", address: "vsphere_virtual_disk.web-2_taken", path: "volumes/web-2/taken.vmdk", name: "taken", instance_name: "x", attached_to: "x", observed_at: Time.current, declared_gb: 1)
    press("instance", defaults)
    naming = "Use 1 to 12 lowercase letters, digits and hyphens, starting with a letter"
    sizing = "Type a size from 1 to 65,536 GB"
    {
      [ { name: "Data", size_gb: "1" } ] => [ naming ], [ { name: "averylongname", size_gb: "1" } ] => [ naming ], [ { name: "", size_gb: "5" } ] => [ "Enter a name" ],
      [ { name: "data", size_gb: "0" } ] => [ sizing ], [ { name: "Data 1", size_gb: "" } ] => [ naming, sizing ], [ { name: "data", size_gb: "65537" } ] => [ sizing ],
      [ { name: "data", size_gb: "1" }, { name: "data", size_gb: "2" } ] => [ "data is used twice. Choose another name" ],
      [ { name: "taken", size_gb: "1" } ] => [ "A volume taken of web-2 is there already. Choose another name" ]
    }.each do |rows, words|
      volumes(*rows)
      follow
      expect(problems).to eq(words)
      expect(page.css(".rs-row [autofocus]").size).to eq(1)
    end
    volumes(*Array.new(15) { |i| { name: "v#{i}", size_gb: "1" } })
    follow
    expect(problems).to eq([ "An instance takes 14 volumes at most. Remove 1" ])
    expect(page.at_css("button[name=add_volume]")).to be_nil
    volumes(*Array.new(14) { |i| { name: "v#{i}", size_gb: "1" } }, button: { add_volume: "1" })
    expect(draft.rows.size).to eq(14)
    volumes(attach: [ other ])
    follow
    expect(problems).to eq([ "cache belongs to tenant quarry. Remove it to go on" ])
    unsized = kept!("unsized", "web-old", declared_gb: nil)
    volumes(attach: [ unsized ])
    follow
    expect(problems).to eq([ "unsized's size isn't known yet. Refresh on Instances, or remove it" ])
    held = kept!("held", "lab-9")
    open = ChangeRequest.create!(root: "orchard", title: "Delete", kind: "volume_delete", state: "waiting_for_approval", volume_path: held.path,
                                 files: [ { "volumes" => { "name" => "lab-9", "volumes" => [] } } ], **ChangeRequest.requested_by(operator))
    volumes(attach: [ held ])
    follow
    expect(problems).to eq([ "Change ##{open.id} is changing held. Finish it first, or remove it. Open it" ])
    expect(page.css("#attach_pick option").map(&:text)).to eq([ "unsized · from web-old" ]) # not held, whose file a change has open
    held.update!(instance_name: "db-1", attached_to: "db-1")
    open_step("volumes")
    expect(problems).to eq([ "held is on db-1 now. Remove it to go on" ])
    held.update!(removed_at: Time.current)
    open_step("volumes")
    expect(problems).to eq([ "held isn't there any more. Remove it to go on" ])
    expect(ChangeRequest.where(kind: "request")).to be_empty
  end

  # The name of a retired instance whose volumes are kept is taken only with every one of them (VOLUME-DISKS part 2): then
  # its change deletes volumes_<name>.tf, and nothing of the name is kept any more. Instance lets the name by, since it is
  # put right on Volumes.
  it "takes a retired instance's name only when it attaches every volume kept under it, and offers them" do
    data = kept!("data", "web-2")
    logs = kept!("logs", "web-2")
    press("instance", defaults)
    follow
    expect(page.at_css("#kept_volumes").text.squish).to eq("web-2 had volumes before. Attach them, or choose another name. Attach data and logs")
    expect(page.at_css("#continue")).to be_nil # no Skip
    volumes(attach: [ data ])
    follow
    expect(response.request.path).to end_with("/volumes")
    expect(page.at_css("#kept_volumes").text).to include("Attach logs")
    expect(problems).to be_empty # said once
    press("volumes", { rows: { "1" => { volume_id: data.id.to_s } } }, button: { attach_kept: "1" })
    follow
    expect(page.at_css("#kept_volumes")).to be_nil
    expect(draft.rows.map { _1["volume_id"] }).to eq([ data.id, logs.id ])
    ask(volumes: volume_rows({ name: "extra", size_gb: "3" }, { volume_id: data.id }, { volume_id: logs.id }))
    change = ChangeRequest.sole
    expect(change.files.first.dig("write", "volumes").map { _1["path"] }).to eq(%w[volumes/web-2/extra.vmdk volumes/web-2/data.vmdk volumes/web-2/logs.vmdk])
    expect(change.file_operations.last).to eq([ :delete, "tf-config/tenants/orchard/volumes_web-2.tf" ])
    change.update!(state: "rejected")
    kept!("data", "web-2", tenant: "quarry", address: "vsphere_virtual_disk.web-2_data2") # the name kept in another root too
    another_request!
    ask
    expect(problems).to eq([ "web-2's volumes are still kept in tenant quarry: delete them, or choose another name" ])
    ask(tenant: "") # which tenant's they are can't be told yet: once one is chosen, it may be able to attach them
    expect(problems).to eq([ "Tenant is required" ])
  end

  it "gives units past the controller's own 7 once six are taken" do
    ask(volumes: volume_rows(*Array.new(8) { |i| { name: "v#{i}", size_gb: "1" } }))
    expect(ChangeRequest.sole.files.first.dig("write", "volumes").map { _1["unit"] }).to eq([ 1, 2, 3, 4, 5, 6, 8, 9 ])
  end

  it "keeps a volume attached before the tenant was changed, with its problem, until it is removed" do
    uploads = kept!("uploads", "web-old")
    press("instance", defaults)
    volumes(attach: [ uploads ])
    press("services")
    press("instance", { **defaults, tenant: "quarry" }, button: { go: "review" })
    follow
    expect(response.request.path).to end_with("/volumes") # the first step with a problem, on the way to Review
    expect(problems).to eq([ "uploads belongs to tenant orchard. Remove it to go on" ])
    open_step("review")
    expect(problems("#review_volumes")).to eq([ "uploads belongs to tenant orchard. Remove it to go on" ])
    expect(page.at_css("#continue")).to be_nil
    expect(page.at_css(".say").text.squish).to eq("Fix Volumes to send this")
  end

  it "ignores a Remove of a row it doesn't have, and an Attach of a volume it doesn't offer" do
    press("instance", defaults)
    volumes({ name: "data", size_gb: "1" }, button: { remove_volume: "5" })
    expect(draft.rows.map { _1["name"] }).to eq([ "data" ])
    volumes({ name: "data", size_gb: "1" }, { volume_id: "999999" }, "junk", button: { attach_volume: "1", attach_pick: kept!("cache", "x", tenant: "quarry").id.to_s })
    expect(draft.rows.map { _1["name"] }).to eq([ "data", "" ])
  end

  # VOLUME-ROLES, REQUEST-STEPS (owner, 2026-12-22): with a volume in the request, each service that stores data, one added
  # for another too, has its disk chosen, or is refused.
  describe "each service's disk" do
    let(:uploads) { kept!("uploads", "web-old") }
    let(:plausible) { { plausible: { hostname: "stats.example.net" } } }

    before do
      StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "c" * 40)
      Integration.transaction { Integration.for("vm_access").change!(settings: { user: "opsuser" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }
    end

    def disks(plausible: nil, docker: nil) = { plausible: { data_volume: plausible }, docker: { data_root_volume: docker } }.transform_values(&:compact)

    # And no deploy key: these aren't about it.
    def pick(**on)
      press("services", cards("plausible", inputs: plausible, disks: disks(**on)))
      draft.update_columns(form: draft.form.merge("deploy_key" => "none"))
    end

    def with_volumes
      press("instance", defaults)
      volumes({ name: "data", size_gb: "100" }, attach: [ uploads ]) # rows 1 and 2
    end

    def choices(role) = page.css("#card_#{role} .rs-disk label").map { [ _1.text.squish, _1.at_css("input")["checked"].present? ] }

    it "asks, with nothing chosen, refuses each left unchosen, on the step and when sent, and writes the ones chosen" do
      with_volumes
      follow
      expect(page.at_css(".rs-sub").text).to eq("Where a service keeps its data can’t be changed later.")
      expect(choices("plausible")).to eq([ [ "System disk", false ], [ "data 100 GB", false ], [ "uploads 20 GB", false ] ])
      pick
      follow
      expect(problems("#card_plausible")).to eq([ "Choose where Plausible keeps its data" ])
      expect(problems("#card_docker")).to eq([ "Choose where Docker keeps its files" ])
      expect(page.at_css("#card_docker .rs-disk legend").text).to include("Docker’s files")
      expect(page.at_css("#card_docker").text).to include("Includes the files of apps you run in Docker.")
      pick(plausible: "row:1")
      follow
      expect(choices("plausible")[1]).to eq([ "data 100 GB", true ])
      expect(problems).to eq([ "Choose where Docker keeps its files" ])

      # Straight to Review, past the step.
      draft.update!(reached: 3)
      open_step("review")
      expect(problems("#review_services")).to eq([ "Choose where Docker keeps its files" ])
      expect(page.at_css("#review_docker .w").text.squish).to eq("Not chosen")
      send_request
      expect(ChangeRequest.count).to eq(0)

      pick(plausible: "row:1", docker: "system")
      follow
      expect(page.at_css("#review_plausible .w").text.squish).to eq("Data on volume data")
      expect(page.at_css("#review_docker").text.squish).to eq("DockerAdded for Plausible Files on System disk")
      expect(page.css("#review_volumes dd").map { _1.text.squish }).to eq([ "100 GB, newPlausible", "20 GB, from web-oldNo service uses it" ])
      expect(page.text).not_to include("/srv/", "/var/lib")
      send_request
      expect(ChangeRequest.sole.services_file["services"]).to eq("docker" => {}, "plausible" => { "hostname" => "stats.example.net", "data_volume" => "data" })
    end

    it "asks nothing with no volume, and Review says the system disk" do
      ask(services: cards("plausible", inputs: plausible), review: true)
      expect(page.css("#review_services .w").map { _1.text.squish }).to eq([ "Data on System disk", "Files on System disk" ])
      send_request
      expect(ChangeRequest.sole.services_file.dig("services", "plausible")).to eq("hostname" => "stats.example.net")
    end

    it "keeps a volume named system apart from the system disk" do
      press("instance", defaults)
      volumes({ name: "system", size_gb: "5" })
      pick(plausible: "row:1", docker: "system")
      follow
      send_request
      expect(ChangeRequest.sole.services_file["services"].transform_values { _1.slice("data_volume", "data_root_volume") }).to eq("docker" => {}, "plausible" => { "data_volume" => "system" })
    end

    it "refuses a choice whose volume was removed, Docker's too, with others left and with none, on the step, on Review and when sent" do
      with_volumes
      pick(plausible: "row:1", docker: "row:1")
      press("volumes", { rows: { "1" => { name: "data", size_gb: "100" }, "2" => { volume_id: uploads.id.to_s } } }, button: { remove_volume: "1" })
      expect(draft.form["disks"]).to eq("docker" => { "data_root_volume" => { "on" => "gone", "name" => "data" } }, "plausible" => { "data_volume" => { "on" => "gone", "name" => "data" } })
      gone = [ "Volume data was removed. Choose again" ] * 2
      [ -> { }, -> { press("volumes", { rows: { "2" => { volume_id: uploads.id.to_s } } }, button: { remove_volume: "2" }) } ].each do |step|
        step.call
        press("volumes", { rows: draft.rows.to_h { |row| [ row["id"].to_s, { volume_id: row["volume_id"] } ] } })
        follow
        expect(problems).to eq(gone)
        open_step("review")
        expect(problems("#review_services")).to eq(gone)
        send_request
        expect(ChangeRequest.count).to eq(0)
        pick # Continue, nothing picked: still gone, not forgotten
        follow
        expect(problems).to eq(gone)
      end
      expect(choices("docker")).to eq([ [ "System disk", false ] ])
      pick(plausible: "system", docker: "system")
      follow
      send_request
      expect(ChangeRequest.count).to eq(1)
    end

    it "follows the row, not the name: renamed, swapped, repeated, emptied, and a removed one's name used again" do
      press("instance", defaults)
      volumes({ name: "a", size_gb: "1" }, { name: "b", size_gb: "2" })
      pick(plausible: "row:1", docker: "row:2")
      on = -> { draft.request.then { |request| [ request.placed("plausible", "data_volume"), request.placed("docker", "data_root_volume") ].map { |placed| placed.name.presence || placed.state } } }
      { %w[a b] => %w[a b], %w[media b] => %w[media b], %w[b a] => %w[b a], %w[b b] => %w[b b] }.each do |(first, second), expected|
        press("volumes", { rows: { "1" => { name: first, size_gb: "1" }, "2" => { name: second, size_gb: "2" } } })
        expect(on.call).to eq(expected)
      end
      press("volumes", { rows: { "1" => { name: "", size_gb: "" }, "2" => { name: "b", size_gb: "2" } } })
      expect(on.call).to eq([ :gone, "b" ])
      open_step("services")
      expect(problems("#card_plausible")).to eq([ "Its volume was removed. Choose again" ])
      press("volumes", { rows: { "1" => { name: "", size_gb: "7" }, "2" => { name: "b", size_gb: "2" } } })
      open_step("services")
      expect(choices("plausible")[1]).to eq([ "Unnamed volume 7 GB", true ])
      press("volumes", { rows: { "1" => { name: "a", size_gb: "1" }, "2" => { name: "b", size_gb: "2" } } }, button: { remove_volume: "1" })
      press("volumes", { rows: { "2" => { name: "b", size_gb: "2" } } }, button: { add_volume: "1" })
      press("volumes", { rows: { "2" => { name: "b", size_gb: "2" }, "3" => { name: "a", size_gb: "1" } } })
      expect(draft.rows.map { _1.values_at("id", "name") }).to eq([ [ 2, "b" ], [ 3, "a" ] ])
      expect(draft.request.placed("plausible", "data_volume").state).to eq(:gone)
      pick(plausible: "row:77", docker: "elsewhere") # an id nobody has is refused; anything else leaves what was chosen
      expect(on.call).to eq([ :gone, "b" ])
    end

    it "asks once a volume is added after Services was filled" do
      ask(services: cards("plausible", inputs: plausible), review: true)
      volumes({ name: "data", size_gb: "1" }, button: { go: "review" })
      follow
      expect(response.request.path).to end_with("/services")
      expect(problems.size).to eq(2)
    end
  end

  it "shows an open request's attached volumes as attaching on Disks" do
    uploads = kept!("uploads", "web-old")
    ask(volumes: volume_rows({ volume_id: uploads.id }))
    change = ChangeRequest.sole
    get disks_path
    row = page.at_css("#volume_#{uploads.id}")
    expect(row.at_css(".c-disk").text).to include("Attaching")
    expect(row.at_css(".c-act a")["href"]).to eq(change_request_path(change))
  end
end
