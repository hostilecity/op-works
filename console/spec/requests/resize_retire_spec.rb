require "rails_helper"

# Resize and Retire (P2-RESIZE-RETIRE, FR-2.3, AC-2.2; mockup instance.html cards E and F).
RSpec.describe "Resize and retire", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let(:image) { "/rails/storage/images/debian13-2026-w47.ova" }
  let(:values) { { "name" => "sandbox", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "fleet_agent" => true, "image_ovf" => image } }
  let!(:small) { InstanceType.create!(name: "Small", vcpus: 1, memory_gb: 2, disk_gb: 20) }
  let!(:medium) { InstanceType.create!(name: "Medium", vcpus: 2, memory_gb: 4, disk_gb: 40) }
  let!(:instance) do
    Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, num_cpus: 1, memory_mb: 2048, disk_gb: 40,
                     guest_grows_disk: true)
  end
  let!(:requested) do
    ChangeRequest.create!(root: "legacy/fleet", title: "Request sandbox in fleet (Legacy)", state: "applied", files: [ { "write" => values } ], merge_sha: "c" * 40, merged_at: 1.day.ago,
                          guest_grows_disk: true, **ChangeRequest.requested_by(operator))
  end

  def page = Nokogiri::HTML(response.body)

  def resize(check: false, **form) = post resize_instance_path(instance), params: { resize_request: { size: medium.id.to_s }.merge(form), check: (check ? "1" : nil) }.compact

  before { HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com") }

  it "shows both cards with the size it has picked, a link to Disks in place of the disk, and the name to type" do
    get instance_path(instance, tab: "settings")
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(page.at_css("input[name='resize_request[size]'][checked]")["value"]).to eq(small.id.to_s)
    expect(page.at_css("input#resize_request_disk_gb")).to be_nil # the disk grows on Disks (VOLUME-DISKS)
    expect(page.at_css("#resize a[href='#{disks_path(instance: 'sandbox')}']").text).to eq("Disks")
    expect(page.text).to include("Now 1 vCPU, 2 GB, 40 GB, on the public network, which a resize keeps.", "Disks are on Disks.", "Type sandbox to confirm",
                                 "tf-config/projects/fleet/instance_sandbox.tf", "the console retires its host in fleet-cmdb too", "the change's page says which")
    expect(page.text).not_to include("Needs the instance off")
  end

  it "checks without opening anything: power-off notice and the capacity net of the size it has" do
    resize(check: true)
    expect(response).to have_http_status(:ok)
    expect(page.text).to include("Needs the instance off", "Fits", "Adds 1 vCPU, 2 GB memory")
    expect(ChangeRequest.count).to eq(1)
  end

  it "refuses a resize that still sends a disk, pointing to Disks (VOLUME-DISKS)" do
    resize(disk_gb: "60")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#resize").text).to include("Resize doesn't change the disk: grow the system disk on Disks.")
    resize(disk_gb: "")
    expect(response).to have_http_status(:unprocessable_content)
    expect(ChangeRequest.count).to eq(1)
  end

  it "opens a resize that writes the file again with the console's values and the new vCPU and memory, never the disk (AC-2.2)" do
    resize
    change = ChangeRequest.order(:id).last
    expect(response).to redirect_to(change_request_path(change))
    expect(change).to have_attributes(kind: "resize", title: "Resize sandbox in fleet (Legacy) to 2 vCPU, 4 GB", state: "proposing")
    expect(change.files).to eq([ { "write" => values.merge("num_cpus" => 2, "memory_mb" => 4096) } ])
    # A VM requested before FLEET-AGENT-SERVICE keeps its file's fleet_agent line; its first-boot token is gone (FLEET-AGENT-SERVICE).
    expect(change.file_operations.sole.last.content).to include("  fleet_agent = true\n").and(satisfy { !_1.include?("fleet_token") })
    expect(Run.order(:id).last).to have_attributes(job_type: "propose")
  end

  it "keeps the network: the one it was requested on, or public for a request from before the choice (R124-3)" do
    resize
    expect(ChangeRequest.order(:id).last.file_operations.sole.last.content).to include("network_ids.public") # no network key
    ChangeRequest.order(:id).last.update!(state: "rejected")
    requested.update!(files: [ { "write" => values.merge("network" => "private") } ])
    resize
    change = ChangeRequest.order(:id).last
    expect(change.files.sole["write"]).to include("network" => "private")
    expect(change.file_operations.sole.last.content).to include("network_ids.private")
  end

  it "keeps the disk it has, even for a catalog size with a smaller one" do
    resize(size: small.id.to_s)
    expect(page.text).to include("That is the size it has")
    resize(size: SizeFields::CUSTOM, vcpus: "1", memory_gb: "3")
    expect(ChangeRequest.order(:id).last.files.sole["write"]).to include("memory_mb" => 3072, "disk_gb" => 40)
  end

  it "listens for live refreshes on the page, not on a refused form's answer, whose address takes only POST (R154-1)" do
    get instance_path(instance, tab: "settings")
    expect(page.at_css("turbo-cable-stream-source")).to be_present
    resize(size: SizeFields::CUSTOM, vcpus: "0", memory_gb: "2")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("turbo-cable-stream-source")).to be_nil
  end

  it "refuses a protected shrink, a bad number and a size over capacity" do
    resize(size: SizeFields::CUSTOM, vcpus: "1.5", memory_gb: "2")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.text).to include("must be a whole number")
    instance.update!(protected: true, num_cpus: 4)
    resize(size: SizeFields::CUSTOM, vcpus: "2", memory_gb: "4")
    expect(page.text).to include("vCPU can't shrink: sandbox is protected")
    resize(size: SizeFields::CUSTOM, vcpus: "4", memory_gb: "40")
    expect(page.text).to include("Memory would need")
    expect(ChangeRequest.count).to eq(1)
  end

  it "asks to accept a warning past 80% of the host" do
    resize(size: SizeFields::CUSTOM, vcpus: "14", memory_gb: "2")
    expect(page.text).to include("Resize anyway, past 80% of the host")
    resize(size: SizeFields::CUSTOM, vcpus: "14", memory_gb: "2", accept_warning: "1")
    expect(ChangeRequest.order(:id).last).to have_attributes(kind: "resize")
  end

  it "says why it can't resize or retire: hand-written, not created, size unknown, an open change, protected" do
    requested.update!(merge_sha: nil, merged_at: nil) # never merged: main's file isn't the console's
    get instance_path(instance, tab: "settings")
    expect(page.text).to include("Its file is hand-written: convert it", "Its file is hand-written: retire it in a pull request")
    expect(page.at_css("input[name='resize_request[size]']")).to be_nil
    resize
    expect(page.at_css("#resize").text).to include("Its file is hand-written")
    requested.update!(merge_sha: "c" * 40, merged_at: 1.day.ago)

    open = ChangeRequest.propose!(root: "legacy/fleet", title: "Resize", files: [ { "write" => values.merge("disk_gb" => 50) } ], actor: operator, kind: "resize")
    get instance_path(instance, tab: "settings")
    expect(page.text).to include("already has a change waiting (##{open.id}): finish it first.")
    open.update!(state: "rejected")

    instance.update!(memory_mb: nil)
    get instance_path(instance, tab: "settings")
    expect(page.text).to include("Its size isn't known yet")
    instance.update!(in_state: false, memory_mb: 2048)
    get instance_path(instance, tab: "settings")
    expect(page.text).to include("sandbox isn't created yet")
    instance.update!(in_state: true, protected: true)
    get instance_path(instance, tab: "settings")
    expect(page.text).to include("sandbox is protected: it can't be retired")
    post retire_instance_path(instance), params: { confirm_name: "sandbox" }
    expect(response).to have_http_status(:unprocessable_content)
    instance.update!(in_git: false, protected: false)
    get instance_path(instance, tab: "settings")
    expect(page.text).to include("sandbox is no longer in git")
  end

  it "grows an imported VM's disk from Disks like any other's, in the one VM shape, pointing to the runbook for its filesystem (VM-ONE-SHAPE)" do
    requested.update!(state: "rejected", merge_sha: nil, merged_at: nil) # no request: the VM was imported (#102)
    imported = values.except("image_ovf").merge("network" => "public", "disk_label" => "Hard disk 1")
    instance.update!(guest_grows_disk: false, file_values: imported, observed_at: Time.current)
    get disks_path(grow: "sandbox")
    expect(page.at_css("dialog").text).to include("follow the README's disk-resize runbook")
    post grow_disk_path(instance), params: { resize_request: { disk_gb: "60" } }
    change = ChangeRequest.order(:id).last
    expect(change).to have_attributes(kind: "resize", title: "Grow sandbox's system disk in fleet (Legacy) to 60 GB")
    expect(change.files).to eq([ { "write" => imported.merge("disk_gb" => 60) } ])
    expect(change.file_operations.sole.last.body).to include(%(source = "../../modules/vm"\n), %(disk_gb     = 60\n), %(disk_label  = "Hard disk 1"\n))
  end

  it "refuses values from before VM-ONE-SHAPE, whose disk label isn't known until they're backfilled or a plan reads the converted file" do
    requested.update!(files: [ { "write" => values.except("disk_label") } ])
    get instance_path(instance, tab: "settings")
    expect(page.at_css("#resize").text).to include("Can't resize here", "Its disk label isn't known yet: refresh, then resize.")
    resize
    expect(response).to have_http_status(:unprocessable_content)
    expect(ChangeRequest.count).to eq(1)
  end

  it "retires once the name is typed: a change deleting its file (FR-2.3)" do
    post retire_instance_path(instance), params: { confirm_name: "sand" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.text).to include("Nothing was done: type sandbox exactly to confirm.")
    expect(ChangeRequest.count).to eq(1)

    post retire_instance_path(instance), params: { confirm_name: " sandbox " }
    change = ChangeRequest.order(:id).last
    expect(response).to redirect_to(change_request_path(change))
    expect(change).to have_attributes(kind: "retire", title: "Retire sandbox in fleet (Legacy)", files: [ { "delete" => "tf-config/projects/fleet/instance_sandbox.tf" } ])
    expect(change.fleet_host_id).to be_nil # the console didn't pre-register its host
  end

  it "says a retired file is no longer the console's, even if one by that name is back" do
    ChangeRequest.create!(root: "legacy/fleet", title: "Retire", kind: "retire", state: "applied", files: [ { "delete" => instance.instance_file } ], merge_sha: "d" * 40,
                          merged_at: 1.hour.ago, **ChangeRequest.requested_by(operator))
    get instance_path(instance, tab: "settings")
    expect(page.text).to include("Its file is hand-written: convert it")
  end

  it "counts a change merged but not applied as waiting, and its values as main's (review R91-3)" do
    merged = ChangeRequest.create!(root: "legacy/fleet", title: "Resize", kind: "resize", state: "failed", files: [ { "write" => values.merge("disk_gb" => 50) } ],
                                   merge_sha: "e" * 40, merged_at: 1.hour.ago, **ChangeRequest.requested_by(operator))
    get instance_path(instance, tab: "settings")
    expect(page.text).to include("already has a change waiting (##{merged.id})")
    merged.update!(state: "applied")
    resize
    expect(ChangeRequest.order(:id).last.files.sole["write"]).to include("disk_gb" => 50, "num_cpus" => 2) # main's disk, not vSphere's
    expect(ResizeRequest.new(instance:).generated_values).to include("disk_gb" => 50)
  end

  it "keeps an instance's volumes in its volumes file, with those a retire of its name kept before (VOLUME-DISKS)" do
    volumes = [ { "name" => "data", "size_gb" => 10, "unit" => 1, "path" => "volumes/sandbox/data.vmdk" }, { "name" => "logs", "size_gb" => 3, "unit" => 2, "path" => "volumes/web/logs.vmdk" } ]
    requested.update!(files: [ { "write" => values.merge("disk_uuid" => true, "volumes" => volumes) } ])
    instance.update!(disk_count: 3)
    Volume.create!(tenant: "legacy/fleet", address: "vsphere_virtual_disk.sandbox_old", path: "volumes/sandbox/old.vmdk", name: "old", declared_gb: 5, volumes_file: "sandbox", observed_at: Time.current)
    Volume.create!(tenant: "legacy/fleet", address: "vsphere_virtual_disk.sandbox_gone", path: "volumes/sandbox/gone.vmdk", name: "gone", declared_gb: 5, volumes_file: "sandbox",
                   observed_at: Time.current, removed_at: Time.current)
    change = RetireRequest.new(instance:).submit!(actor: operator)
    expect(change.files).to eq([ { "delete" => "tf-config/projects/fleet/instance_sandbox.tf" },
                                 { "volumes" => { "name" => "sandbox", "volumes" => [ { "name" => "old", "size_gb" => 5, "path" => "volumes/sandbox/old.vmdk" },
                                                                                      { "name" => "data", "size_gb" => 10, "path" => "volumes/sandbox/data.vmdk" },
                                                                                      { "name" => "logs", "size_gb" => 3, "path" => "volumes/web/logs.vmdk" } ] } } ])
    file = change.file_operations.last.last
    expect([ file.path, file.body.scan(/vmdk_path\s+= "([^"]+)"/).flatten ]).to eq([ "tf-config/projects/fleet/volumes_sandbox.tf", %w[volumes/sandbox/data.vmdk volumes/sandbox/old.vmdk volumes/web/logs.vmdk] ])
    expect(RetireRequest.new(instance:).refusal).to eq("Change ##{change.id} changes sandbox's volumes file: finish it first.")
  end

  it "refuses a retire while its volumes file is changing, or of disks its file doesn't declare" do
    expect(RetireRequest.new(instance:).refusal).to be_nil
    instance.update!(disk_count: 2)
    expect(RetireRequest.new(instance:).refusal).to eq("sandbox has disks its file doesn't declare: retire it in a pull request.")
    instance.update!(disk_count: 1)
    Instance.create!(tenant: "legacy/fleet", name: "web", address: "module.web", in_git: true, in_state: true)
    attach = ChangeRequest.propose!(root: "legacy/fleet", title: "Attach", kind: "volume_attach", actor: operator,
                                    files: [ { "write" => values.merge("name" => "web", "disk_uuid" => true, "volumes" => [ { "name" => "old", "size_gb" => 5, "unit" => 1, "path" => "volumes/sandbox/old.vmdk" } ]) },
                                             { "volumes" => { "name" => "sandbox", "volumes" => [] } } ])
    expect(RetireRequest.new(instance:).refusal).to eq("Change ##{attach.id} changes sandbox's volumes file: finish it first.")
  end

  it "opens one change when two forms for one instance submit, checking again under the lock (review R91-1)" do
    first, second = Array.new(2) { ResizeRequest.new(instance:, size: medium.id.to_s) }
    retire = RetireRequest.new(instance:)
    [ first, second, retire ].each { expect(_1).to be_valid } # both checked before either opened
    expect(first.submit!(actor: operator)).to be_a(ChangeRequest)
    expect(second.submit!(actor: operator)).to be_nil
    expect(second.errors[:base].join).to include("already has a change waiting")
    expect(retire.submit!(actor: operator)).to be_nil
    expect(ChangeRequest.pending.count).to eq(1)
  end

  it "turns the database's refusal of a second pending change into the form's error" do
    ChangeRequest.propose!(root: "legacy/fleet", title: "Resize", files: [ { "write" => values.merge("disk_gb" => 50) } ], actor: operator, kind: "resize")
    allow(ChangeRequest).to receive(:pending_for).and_return(nil) # as if the check had raced
    resize
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.text).to include("Another change for this instance was opened just now")
    expect(ChangeRequest.pending.count).to eq(1)
  end
end
