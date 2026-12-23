require "rails_helper"

# A volume's create_directories (Generated::InstanceFile.volume_values, 2026-12-23): the provider replaces the disk when it
# changes, so whatever writes a volume's block again writes the value it had. Volumes from before have true, new ones false.
RSpec.describe Generated::InstanceFile, "a volume's create_directories" do
  include ActiveJob::TestHelper

  let(:operator) { create(:operator) }
  let(:made) { { "volumes/web-1/data.vmdk" => true, "volumes/web-1/logs.vmdk" => false, "volumes/old/media.vmdk" => true, "volumes/old/tmp.vmdk" => false } }
  let(:volumes) { [ { "name" => "data", "size_gb" => 10, "unit" => 1, "path" => "volumes/web-1/data.vmdk" }, { "name" => "logs", "size_gb" => 5, "unit" => 2, "path" => "volumes/web-1/logs.vmdk", "create_directories" => false } ] }
  let(:web) { rename_instance!("web-1", values: rename_values("web-1", "volumes" => volumes), disk_count: 3, guest_id: "debian11_64Guest") }

  before do
    new_tenant!("shop", root_written: true)
    vm_access!
    HostCapacity.create!(vcpus: 64, memory_gb: 128, disk_gb: 4000, set_by_label: operator.email)
    run = Run.create!(job_type: "image_build", state: "succeeded", parameters: { "family" => "debian13" }, **Run.starter_columns(operator))
    Image.create!(family: "debian13", version: "debian13-2.0.0", state: "built", build_run: run, built_at: 1.week.ago, commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64,
                  ova_path: "/rails/storage/images/debian13-2.0.0/debian13-2.0.0.ova", promoted_at: 1.day.ago)
    web
    made.each do |path, makes|
      origin, name = path.split("/").drop(1).then { |folder, file| [ folder, File.basename(file, ".vmdk") ] }
      Volume.create!(tenant: "shop", address: "vsphere_virtual_disk.#{origin}_#{name}", path:, name:, declared_gb: 10, recorded_gb: 10, real_gb: 10, observed_at: Time.current, create_directories: makes,
                     **(origin == "web-1" ? { instance_name: "web-1", attached_to: "web-1" } : { volumes_file: "old" }))
    end
  end

  # What every file a change writes says of each volume: { path => create_directories }.
  def written(change)
    change.file_operations.filter_map { |operation, file| file.content if operation == :write }.join("\n")
          .scan(/vmdk_path\s+= "([^"]+)".*?create_directories = (true|false)/m).to_h { |path, makes| [ path, makes == "true" ] }
  end

  def volume(path) = Volume.find_by!(path:)

  def submitted(form) = form.submit!(actor: operator) || raise(form.errors.full_messages.to_sentence)

  it "stays what it was through every change, a new volume's alone being chosen: false" do
    mine = made.slice("volumes/web-1/data.vmdk", "volumes/web-1/logs.vmdk")
    kept = made.except(*mine.keys)
    add = -> { VolumeRequest.new(action: "add", instance_id: web.id, name: "new", size_gb: 5) }
    attach = ->(path) { VolumeRequest.new(action: "attach", instance_id: web.id, volume_id: volume(path).id) }
    grow = ->(path) { VolumeChangeRequest.new(action: "grow", volume_id: volume(path).id, size_gb: 50) }
    {
      add => mine.merge("volumes/web-1/new.vmdk" => false),
      -> { attach.("volumes/old/media.vmdk") } => mine.merge(kept), -> { attach.("volumes/old/tmp.vmdk") } => mine.merge(kept),
      -> { grow.("volumes/web-1/data.vmdk") } => mine, -> { grow.("volumes/web-1/logs.vmdk") } => mine, -> { grow.("volumes/old/tmp.vmdk") } => kept, -> { grow.("volumes/old/media.vmdk") } => kept,
      -> { VolumeChangeRequest.new(action: "delete", volume_id: volume("volumes/old/media.vmdk").id) } => { "volumes/old/tmp.vmdk" => false },
      -> { ResizeRequest.new(instance: web, size: "custom", vcpus: 1, memory_gb: 2, accept_warning: true) } => mine,
      -> { RebuildRequest.new(instance: web) } => mine, -> { RenameRequest.new(instance: web, name: "shop-1") } => mine, -> { RetireRequest.new(instance: web) } => mine
    }.each_with_index do |(form, expected), i|
      change = submitted(form.call)
      expect(written(change)).to eq(expected), "#{i}: #{change.title}: #{written(change)}"
      change.update!(state: "rejected")
    end
  end

  it "is main's again when main has another than the console recorded, read from its file" do
    file = Generated::VolumesFile.new(tenant: "shop", name: "old", volumes: Volume.unattached.map(&:file_values))
    expect(Generated::VolumesFile.parse(file.content)).to eq([ { "name" => "media", "size_gb" => 10, "path" => "volumes/old/media.vmdk" },
                                                              { "name" => "tmp", "size_gb" => 10, "path" => "volumes/old/tmp.vmdk", "create_directories" => false } ])
    expect(Generated::VolumesFile.new(tenant: "shop", name: "old", volumes: Generated::VolumesFile.parse(file.content)).content).to eq(file.content)
  end

  it "is true when it isn't said, so a file from before stays as it is, byte for byte" do
    plain = volumes.map { _1.except("create_directories") }
    content = ->(list) { described_class.new(tenant: "shop", **rename_values("web-1", "volumes" => list).symbolize_keys).content }
    expect(content.(plain)).to eq(content.(plain.map { _1.merge("create_directories" => true) })).and include("  create_directories = true\n")
    expect(content.(plain)).not_to include("create_directories = false")
    expect(content.(volumes).sub("create_directories = false", "create_directories = true").sub(/sha256:\h+/, "")).to eq(content.(plain).sub(/sha256:\h+/, ""))
    expect { content.([ plain.first.merge("create_directories" => "no") ]) }.to raise_error(ArgumentError, "a volume's create_directories is true or false")
  end
end
