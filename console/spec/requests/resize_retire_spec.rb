require "rails_helper"

# Resize and Retire (P2-RESIZE-RETIRE, FR-2.3, AC-2.2; mockup instance.html cards E and F).
RSpec.describe "Resize and retire", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let(:image) { "/rails/storage/images/debian13-2026-w47.ova" }
  let(:values) { { "name" => "sandbox", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "fleet_agent" => true, "image_ovf" => image } }
  let!(:small) { InstanceType.create!(name: "Small", vcpus: 1, memory_gb: 2, disk_gb: 20) }
  let!(:medium) { InstanceType.create!(name: "Medium", vcpus: 2, memory_gb: 4, disk_gb: 40) }
  let!(:instance) do
    Instance.create!(project: "fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, num_cpus: 1, memory_mb: 2048, disk_gb: 40, fleet_agent: true)
  end
  let!(:requested) do
    ChangeRequest.create!(project: "fleet", title: "Request sandbox (fleet)", state: "applied", files: [ { "write" => values } ], **ChangeRequest.requested_by(operator))
  end

  def page = Nokogiri::HTML(response.body)

  def resize(check: false, **form) = post resize_instance_path(instance), params: { resize_request: { size: medium.id.to_s }.merge(form), check: (check ? "1" : nil) }.compact

  before { HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com") }

  it "shows both cards with the size it has picked, the disk floor and the name to type" do
    get instance_path(instance)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(page.at_css("input[name='resize_request[size]'][checked]")["value"]).to eq(small.id.to_s)
    expect(page.at_css("input#resize_request_disk_gb")).to have_attributes(attributes: include("value" => have_attributes(value: "40"), "min" => have_attributes(value: "40")))
    expect(page.text).to include("Now 1 vCPU, 2 GB, 40 GB.", "Disk at least 40 GB", "grows inside the guest by itself", "Type sandbox to confirm",
                                 "tf-config/projects/fleet/instance_sandbox.tf", "Retire its host in fleet-cmdb yourself")
    expect(page.text).not_to include("Needs the VM off")
  end

  it "checks without opening anything: power-off notice and the capacity net of the size it has" do
    resize(check: true, disk_gb: "60")
    expect(response).to have_http_status(:ok)
    expect(page.text).to include("Needs the VM off", "Fits", "Adds 1 vCPU, 2 GB memory, 20 GB disk")
    expect(ChangeRequest.count).to eq(1)
  end

  it "opens a resize that writes the file again with the console's values and the new size (AC-2.2)" do
    resize(disk_gb: "60")
    change = ChangeRequest.order(:id).last
    expect(response).to redirect_to(change_request_path(change))
    expect(change).to have_attributes(kind: "resize", title: "Resize sandbox (fleet) to 2 vCPU, 4 GB, 60 GB", state: "proposing")
    expect(change.files).to eq([ { "write" => values.merge("num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 60) } ])
    expect(change.token_variable).to be_nil # a resize leaves the user data alone: no token
    expect(change.file_operations.sole.last.content).to include('variable "fleet_token_sandbox"', "default     = null")
    expect(Run.order(:id).last).to have_attributes(job_type: "propose")
  end

  it "keeps the disk when none is typed, even for a catalog size with a smaller one" do
    resize(size: small.id.to_s, disk_gb: "")
    expect(page.text).to include("That is the size it has")
    resize(size: SizeFields::CUSTOM, vcpus: "1", memory_gb: "3", disk_gb: "")
    expect(ChangeRequest.order(:id).last.files.sole["write"]).to include("memory_mb" => 3072, "disk_gb" => 40)
  end

  it "refuses a shrinking disk, a protected shrink, a bad number and a size over capacity" do
    resize(disk_gb: "30")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.text).to include("Disk gb can't shrink: 30 GB is less than the 40 GB it has")
    resize(size: SizeFields::CUSTOM, vcpus: "1.5", memory_gb: "2")
    expect(page.text).to include("must be a whole number")
    instance.update!(protected: true, num_cpus: 4)
    resize(size: SizeFields::CUSTOM, vcpus: "2", memory_gb: "4", disk_gb: "40")
    expect(page.text).to include("Vcpus can't shrink: sandbox is protected")
    resize(size: SizeFields::CUSTOM, vcpus: "4", memory_gb: "40", disk_gb: "40")
    expect(page.text).to include("Memory would need")
    expect(ChangeRequest.count).to eq(1)
  end

  it "asks to accept a warning past 80% of the host" do
    resize(size: SizeFields::CUSTOM, vcpus: "14", memory_gb: "2", disk_gb: "40")
    expect(page.text).to include("Resize anyway, past 80% of the host")
    resize(size: SizeFields::CUSTOM, vcpus: "14", memory_gb: "2", disk_gb: "40", accept_warning: "1")
    expect(ChangeRequest.order(:id).last).to have_attributes(kind: "resize")
  end

  it "says why it can't resize or retire: hand-written, not created, size unknown, an open change, protected" do
    requested.update!(state: "failed")
    get instance_path(instance)
    expect(page.text).to include("Its file is hand-written: convert it", "Its file is hand-written: retire it in a pull request")
    expect(page.at_css("input[name='resize_request[size]']")).to be_nil
    resize
    expect(page.at_css("#resize").text).to include("Its file is hand-written")
    requested.update!(state: "applied")

    open = ChangeRequest.propose!(project: "fleet", title: "Resize", files: [ { "write" => values.merge("disk_gb" => 50) } ], actor: operator, kind: "resize")
    get instance_path(instance)
    expect(page.text).to include("already has an open change (##{open.id})")
    open.update!(state: "rejected")

    instance.update!(memory_mb: nil)
    get instance_path(instance)
    expect(page.text).to include("Its size isn't known yet")
    instance.update!(in_state: false, memory_mb: 2048)
    get instance_path(instance)
    expect(page.text).to include("sandbox isn't created yet")
    instance.update!(in_state: true, protected: true)
    get instance_path(instance)
    expect(page.text).to include("sandbox is protected: it can't be retired")
    post retire_instance_path(instance), params: { confirm_name: "sandbox" }
    expect(response).to have_http_status(:unprocessable_content)
    instance.update!(in_git: false, protected: false)
    get instance_path(instance)
    expect(page.text).to include("sandbox is no longer in git")
  end

  it "says when its image doesn't grow the disk by itself" do
    requested.update!(files: [ { "write" => values.except("image_ovf").merge("fleet_agent" => false) } ])
    get instance_path(instance)
    expect(page.text).to include("follow the README's disk-resize runbook")
  end

  it "retires once the name is typed: a change deleting its file (FR-2.3)" do
    post retire_instance_path(instance), params: { confirm_name: "sand" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.text).to include("Nothing was done: type sandbox exactly to confirm.")
    expect(ChangeRequest.count).to eq(1)

    post retire_instance_path(instance), params: { confirm_name: " sandbox " }
    change = ChangeRequest.order(:id).last
    expect(response).to redirect_to(change_request_path(change))
    expect(change).to have_attributes(kind: "retire", title: "Retire sandbox (fleet)", files: [ { "delete" => "tf-config/projects/fleet/instance_sandbox.tf" } ])
    expect(change.token_variable).to be_nil
  end
end
