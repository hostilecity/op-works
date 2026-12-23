require "rails_helper"

# Resize and Retire (P2-RESIZE-RETIRE, FR-2.3, AC-2.2). Their cards and dialogs in each state are settings_tab_spec.rb's.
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

  def dialog = page.at_css("main dialog.svc-dialog")

  def resize(**form) = post(resize_instance_path(instance), params: { resize_request: { size: medium.id.to_s }.merge(form) })

  def retire_refusal = RetireRequest.new(instance: instance.reload).refusal

  # What the Size and Retire cards show in place of their buttons.
  def reasons
    get instance_path(instance, tab: "settings")
    page.css("#resize_blocked, #retire_blocked").map(&:text)
  end

  before { HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com") }

  it "opens each dialog by its address, with the size it has picked, a link to Disks in place of the disk, and the name to type" do
    get instance_path(instance, tab: "settings", dialog: "resize")
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(page.at_css("input[name='resize_request[size]'][checked]")["value"]).to eq(small.id.to_s)
    expect(page.at_css("input#resize_request_disk_gb")).to be_nil # the disk grows on Disks (VOLUME-DISKS)
    expect(dialog.at_css("a[href='#{instance_path(instance, tab: 'disks')}']").text).to eq("Disks")
    expect(dialog.at_css("button[name=check]")).to be_nil # Resize runs the check
    get instance_path(instance, tab: "settings", dialog: "retire")
    expect(dialog.text.squish).to include("Removes sandbox and its system disk. This can't be undone.", "Type sandbox to confirm")
  end

  # The retire deletes its services file too, which an unmerged change of it would conflict with.
  it "waits for a services change that isn't merged, not for one that failed after its merge" do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    open = ChangeRequest.propose!(root: "legacy/fleet", title: "Install Docker on sandbox", files: [ { "services" => { "name" => "sandbox", "services" => { "docker" => {} } } } ], actor: operator, kind: "services")
    expect(retire_refusal).to eq("Change ##{open.id} changes sandbox's services: finish it first.")
    get instance_path(instance, tab: "settings")
    expect(page.at_css("#retire_blocked a")["href"]).to eq(change_request_path(open))
    open.update!(state: "failed", merge_sha: "d" * 40, merged_at: Time.current, failure: "sandbox didn't answer")
    expect(retire_refusal).to be_nil
  end

  it "refuses a resize that still sends a disk, pointing to Disks (VOLUME-DISKS)" do
    resize(disk_gb: "60")
    expect(response).to have_http_status(:unprocessable_content)
    expect(dialog.at_css("[role=alert]").text).to include("Resize doesn't change the disk: grow the system disk on its Disks tab.")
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
    expect(response).to have_http_status(:unprocessable_content)
    expect(dialog.text).to include("The host would use 14 of 16 vCPU.", "Resize anyway")
    expect(ChangeRequest.count).to eq(1)
    resize(size: SizeFields::CUSTOM, vcpus: "14", memory_gb: "2", accept_warning: "1")
    expect(ChangeRequest.order(:id).last).to have_attributes(kind: "resize")
  end

  it "says why it can't resize or retire: hand-written, not created, size unknown, an open change, protected" do
    requested.update!(merge_sha: nil, merged_at: nil) # never merged: main's file isn't the console's
    expect(reasons).to eq([ "Managed by hand: can't be resized here", "Managed by hand: can't be retired here" ])
    expect(retire_refusal).to eq("Its file is hand-written: retire it in a pull request that removes tf-config/projects/fleet/instance_sandbox.tf.")
    expect(page.css("#resize_open, #retire_open")).to be_empty
    get instance_path(instance, tab: "settings", dialog: "resize")
    expect(dialog).to be_nil
    resize
    expect(response).to have_http_status(:unprocessable_content)
    expect(dialog.at_css("[role=alert]").text.squish).to eq("Nothing was done. Managed by hand: can't be resized here.")
    expect(dialog.at_css("button[type=submit]")).to be_nil
    requested.update!(merge_sha: "c" * 40, merged_at: 1.day.ago)

    open = ChangeRequest.propose!(root: "legacy/fleet", title: "Grow sandbox's system disk", files: [ { "write" => values.merge("disk_gb" => 50) } ], actor: operator, kind: "resize")
    expect(reasons).to eq([ "Finish the open change first" ] * 2) # a disk's Grow isn't the Size card's
    expect(page.css("#resize_blocked a, #retire_blocked a").map { _1["href"] }.uniq).to eq([ change_request_path(open) ])
    expect(retire_refusal).to eq("sandbox already has a change waiting (##{open.id}): finish it first.")
    post retire_instance_path(instance), params: { confirm_name: "sandbox" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(dialog.at_css("[role=alert]").text.squish).to eq("Nothing was done. Finish the open change first.")
    open.update!(state: "rejected")

    instance.update!(memory_mb: nil)
    expect(reasons).to eq([ "Refresh first: its size isn't known yet" ])
    expect(page.at_css("#resize .setting-state").text).to eq("Not known")
    instance.update!(in_state: false, memory_mb: 2048)
    expect(reasons.first).to eq("Not created yet")
    instance.update!(in_state: true, protected: true)
    expect(reasons).to eq([ "Protected: can't be retired" ])
    expect(retire_refusal).to eq("sandbox is protected: it can't be retired. Unprotect it first (an audited change).")
    post retire_instance_path(instance), params: { confirm_name: "sandbox" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(ChangeRequest.where(kind: "retire")).to be_empty
    instance.update!(in_git: false, protected: false)
    expect(reasons).to eq([ "Already being removed" ] * 2)
    expect(retire_refusal).to eq("sandbox is no longer in git: its file was already removed.")
  end

  it "never resizes or retires the console's own instance, but still grows its disk" do
    allow(MoveRequest).to receive(:console_vm?).and_return(true)
    get instance_path(instance, tab: "settings")
    page = Nokogiri::HTML(response.body)
    File.write(File.join(ENV["RUN_DUMPS"], "console-settings.html"), response.body) if ENV["RUN_DUMPS"]
    expect(page.at_css("#resize_blocked").text).to eq("Runs this console: can't be resized")
    expect(page.at_css("#retire_blocked").text).to eq("Runs this console: can't be retired")
    expect(page.css("#resize_open, #retire_open")).to be_empty
    expect { post resize_instance_path(instance), params: { resize: { size: medium.id } } }.not_to change(ChangeRequest, :count)
    expect(response).to have_http_status(:unprocessable_content)
    expect(ResizeRequest.new(instance:).refusal).to eq("sandbox runs the console: a resize would power it off mid-apply.")
    expect(ResizeRequest.new(instance:, disk_only: true).refusal).to be_nil
  end

  it "grows an imported VM's disk from its Disks tab like any other's, in the one VM shape, pointing to the runbook for its filesystem (VM-ONE-SHAPE)" do
    requested.update!(state: "rejected", merge_sha: nil, merged_at: nil) # no request: the VM was imported (#102)
    imported = values.except("image_ovf").merge("network" => "public", "disk_label" => "Hard disk 1")
    instance.update!(guest_grows_disk: false, file_values: imported, observed_at: Time.current)
    get instance_path(instance, tab: "disks", dialog: "grow")
    expect(page.at_css("#disk_by_hand a")["href"]).to eq("https://github.com/hostilecity/op-works#resize-a-vm-disk")
    post grow_disk_instance_path(instance), params: { resize_request: { disk_gb: "60" } }
    change = ChangeRequest.order(:id).last
    expect(change).to have_attributes(kind: "resize", title: "Grow sandbox's system disk in fleet (Legacy) to 60 GB")
    expect(change.files).to eq([ { "write" => imported.merge("disk_gb" => 60) } ])
    expect(change.file_operations.sole.last.body).to include(%(source = "../../modules/vm"\n), %(disk_gb     = 60\n), %(disk_label  = "Hard disk 1"\n))
  end

  it "refuses values from before VM-ONE-SHAPE, whose disk label isn't known until they're backfilled or a plan reads the converted file" do
    requested.update!(files: [ { "write" => values.except("disk_label") } ])
    expect(reasons).to eq([ "Refresh first: its disk isn't read yet" ])
    expect(ResizeRequest.new(instance:).refusal).to eq("Its disk label isn't known yet: refresh, then resize.")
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
    expect(reasons).to eq([ "After the retire" ]) # until a plan looks for it
    expect(ResizeRequest.new(instance:).refusal).to start_with("Its file is hand-written: convert it")
    instance.update!(observed_at: Time.current)
    expect(reasons).to eq([ "Managed by hand: can't be resized here", "Managed by hand: can't be retired here" ])
  end

  it "counts a change merged but not applied as waiting, and its values as main's (review R91-3)" do
    merged = ChangeRequest.create!(root: "legacy/fleet", title: "Resize", kind: "resize", state: "failed", files: [ { "write" => values.merge("disk_gb" => 50) } ],
                                   merge_sha: "e" * 40, merged_at: 1.hour.ago, **ChangeRequest.requested_by(operator))
    get instance_path(instance, tab: "settings")
    expect(page.at_css("#resize_state").text.squish).to eq("The resize failed, and sandbox may be off. Details")
    expect(ResizeRequest.new(instance:).refusal).to eq("sandbox already has a change waiting (##{merged.id}): finish it first.")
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
