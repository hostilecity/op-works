require "rails_helper"

# Rebuild on the current image, volumes kept (VOLUME-REBUILD, FR-7.2, ADR 0017): what may be rebuilt, and the change it
# opens. The plan's checks are Runs::TerraformPlan's and the jobs' (rebuild_jobs_spec).
RSpec.describe RebuildRequest do
  include ActiveJob::TestHelper

  let(:old_image) { "/rails/storage/images/debian13-2026-w47/debian13-2026-w47.ova" }
  let(:new_image) { "/rails/storage/images/debian13-2026-w51/debian13-2026-w51.ova" }
  let(:data) { { "name" => "data", "size_gb" => 10, "unit" => 1, "path" => "volumes/db-1/data.vmdk" } }
  let(:values) do
    { "name" => "db-1", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0",
      "image_ovf" => old_image, "disk_uuid" => true, "volumes" => [ data ] }
  end
  let(:operator) { create(:operator) }
  let!(:instance) do
    Instance.create!(tenant: "legacy/fleet", name: "db-1", address: "module.db-1", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40,
                     guest_id: "debian11_64Guest", ovf_path: old_image, disk_count: 2)
  end
  let!(:requested) do
    ChangeRequest.create!(root: "legacy/fleet", title: "Request db-1", state: "applied", files: [ { "write" => values } ], merge_sha: "c" * 40, merged_at: 1.day.ago,
                          **ChangeRequest.requested_by(operator))
  end

  def image!(version, promoted: true)
    run = Run.create!(job_type: "image_build", state: "succeeded", parameters: { "family" => "debian13" }, **Run.starter_columns(operator))
    Image.create!(family: "debian13", version:, state: "built", build_run: run, built_at: 1.week.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64,
                  ova_path: "/rails/storage/images/#{version}/#{version}.ova", promoted_at: (1.day.ago if promoted))
  end

  def services!(services)
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.create!(tenant: "legacy/fleet", name: "db-1", state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)
  end

  def refusal = described_class.new(instance: instance.reload).refusal

  before { image!("debian13-2026-w51") }

  it "opens a change that writes its file again with the current image and its marker set to the change's own id, volumes as they are" do
    change = described_class.new(instance:).submit!(actor: operator)
    expect(change).to have_attributes(kind: "rebuild", root: "legacy/fleet", title: "Rebuild db-1 in fleet (Legacy) on debian13-2026-w51", state: "proposing")
    expect(change.files).to eq([ { "write" => values.merge("image_ovf" => new_image, "rebuild" => change.id.to_s) } ])
    content = change.file_operations.sole.last.content
    expect(content).to include(%(  rebuild          = "#{change.id}"\n), %(ovf_path         = "#{new_image}"), "prevent_destroy = true")
    expect(Run.order(:id).last).to have_attributes(job_type: "propose", parameters: { "root" => "legacy/fleet", "change_request" => change.id })
    expect(AuditEvent.where(action: Audit::Actions::CHANGE_PROPOSED).last.changeset).to include("image" => new_image)
    # A second marker is another id: no two rebuilds write the same one.
    change.update!(state: "rejected")
    expect(described_class.new(instance: instance.reload).submit!(actor: operator).files.sole.dig("write", "rebuild")).not_to eq(change.id.to_s)
  end

  it "takes the family's promoted image, its configured default before any, and refuses without one" do
    expect(described_class.new(instance:).image).to eq(label: "debian13-2026-w51", ovf_path: new_image)
    Image.update_all(promoted_at: nil)
    expect(described_class.new(instance:).image).to eq(VmRequest.image)
    instance.update!(guest_id: "otherGuest")
    expect(refusal).to eq("db-1's OS family isn't known: there is no current image to rebuild it on.")
    allow(VmRequest).to receive(:image).and_return({ label: "x", ovf_path: "relative.ova" })
    instance.update!(guest_id: "debian11_64Guest")
    expect(refusal).to eq("x isn't a console image: rebuild once one is promoted.")
  end

  it "is refused for an instance it can't rebuild, saying why" do
    expect(refusal).to be_nil
    instance.update!(in_state: false)
    expect(refusal).to eq("db-1 isn't created yet: rebuild it once main is applied.")
    instance.update!(in_state: true, protected: true)
    expect(refusal).to eq("db-1 is protected: it can't be rebuilt. Unprotect it first (an audited change).")
    instance.update!(protected: false, disk_count: 3)
    expect(refusal).to eq("db-1 has disks its file doesn't declare: rebuild it in a pull request.")
    instance.update!(disk_count: 2)
    requested.update_columns(files: [ { "write" => values.except("image_ovf").merge("disk_label" => "Hard disk 1") } ])
    expect(refusal).to eq("db-1 wasn't created from an image (imported or moved): there is no image to rebuild it from.")
    requested.update_columns(files: [ { "write" => values.except("dns_zone") } ])
    expect(refusal).to start_with("Its file is hand-written")
  end

  it "is refused while another change holds the instance or its services" do
    requested.update!(files: [ { "write" => values } ])
    open = ChangeRequest.create!(root: "legacy/fleet", title: "Grow data", state: "waiting_for_approval", kind: "volume_grow", volume_path: data["path"],
                                 files: [ { "write" => values.merge("volumes" => [ data.merge("size_gb" => 20) ]) } ], **ChangeRequest.requested_by(operator))
    expect(refusal).to eq("db-1 already has a change waiting (##{open.id}): finish it first.")
    expect(described_class.new(instance:).submit!(actor: operator)).to be_nil
    open.update!(state: "applied")
    services!({})
    services = ChangeRequest.create!(root: "legacy/fleet", title: "Services", kind: "services", state: "waiting_for_approval",
                                     files: [ { "services" => { "name" => "db-1", "services" => { "docker" => {} } } } ], **ChangeRequest.requested_by(operator))
    expect(refusal).to eq("Change ##{services.id} for db-1's services is still open: finish it first.")
    services.update!(state: "rejected")
    move = instance_double(ChangeRequest, id: 7)
    allow(ChangeRequest).to receive(:untidy_move_of).with("db-1").and_return(move)
    expect(refusal).to start_with("db-1's move (#7) still has its import and removed files on main")
    allow(ChangeRequest).to receive(:pending_tidy_for).with("db-1").and_return(move)
    expect(refusal).to eq("db-1's move's tidy change (#7) is still open: apply it first.")
  end

  it "is refused while a service keeps data on the system disk, which the rebuild makes again" do
    services!({ "docker" => {}, "postgres" => { "data_volume" => "data" } })
    expect(refusal).to eq("Docker data root is on the system disk, which a rebuild makes again from the image: rebuilding would lose that data.")
    InstanceService.update_all(services: { "docker" => { "data_root_volume" => "data" }, "postgres" => { "data_volume" => "data" } })
    expect(refusal).to be_nil
    InstanceService.update_all(services: { "docker" => {}, "postgres" => {} })
    expect(refusal).to include("Docker data root and PostgreSQL data directory are on the system disk")
    StoredCatalog.delete_all
    expect(refusal).to eq("Its services can't be checked until a plan records the catalog from main: Refresh on Instances, then rebuild.")
    InstanceService.delete_all
    expect(refusal).to be_nil
  end
end
