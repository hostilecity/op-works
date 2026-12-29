require "rails_helper"

# Recording a plan's instances (P1-IMPORT).
RSpec.describe Runs::InstanceSync do
  let(:operator) { create(:operator) }
  let(:run) { Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", **Run.starter_columns(operator)) }
  let(:plan) { Runs::TerraformPlan.parse(file_fixture("plan_fleet.json").read) }

  def sync(tenant: "legacy/fleet", with: plan) = described_class.new(run:, tenant:, plan: with, now: Time.current).call

  it "gives the OS only to the six imported VMs, by tenant, and reloads open Instances pages (R76-10, R76-11)" do
    expect { sync }.to have_enqueued_job(Turbo::Streams::BroadcastStreamJob).with(Turbo::StreamsChannel.send(:stream_name_from, :instances), content: a_string_including("refresh"))
    expect(Instance.order(:name).pluck(:name, :os)).to eq([ [ "fleet", "Debian 13" ], [ "newbox", nil ], [ "sandbox", "Debian 13" ] ])
    Instance.update_all(removed_at: Time.current) # names are unique among current instances (ADR 0023 point 8)
    sync(tenant: "legacy/homealert")
    expect(Instance.where(tenant: "legacy/homealert").pluck(:os)).to all(be_nil) # fleet and sandbox aren't homealert's
  end

  it "records each instance, giving those already in state the imported OS" do
    freeze_time do
      expect(sync).to eq(3)
      fleet = Instance.find_by!(tenant: "legacy/fleet", name: "fleet")
      expect(fleet).to have_attributes(in_git: true, in_state: true, power_state: "on", num_cpus: 2, memory_mb: 4096, disk_gb: 40, ipv4: "192.0.2.21",
                                       dns_name: "fleet-vm.example.net", os: "Debian 13", observed_at: Time.current, last_plan_run: run, protected: false)
      expect(Instance.find_by!(name: "newbox")).to have_attributes(in_state: false, planned_action: "create", os: nil)
    end
  end

  describe "one that was stopped or started from the console (INSTANCE-POWER)" do
    let(:fleet) { Instance.find_by!(name: "fleet") }

    before do
      sync
      run.update_columns(started_at: 10.minutes.ago)
    end

    def synced(**was)
      fleet.update!(was)
      sync
      fleet.reload
    end

    it "isn't stopped any more once a later plan sees it running, whoever started it" do
      expect(synced(power_state: "off", stopped_at: 1.hour.ago, stopped_by_label: "jane@example.com", power_seen_at: 1.hour.ago)).to have_attributes(power_state: "on", stopped_at: nil, stopped_by_label: nil)
    end

    it "keeps what a stop or a start saw after the plan began" do
      expect(synced(power_state: "off", stopped_at: 5.minutes.ago, power_seen_at: 4.minutes.ago)).to have_attributes(power_state: "off", stopped_here?: true)
    end

    it "stays one that was asked to stop while that is on its way, and when the plan began before it was asked" do
      expect(synced(stopped_at: 5.minutes.ago)).to have_attributes(power_state: "on", stopped_at: be_present)
      Run.create!(job_type: "power", state: "running", root: "legacy/fleet", parameters: { "tenant" => "legacy/fleet", "instance" => "fleet", "turn" => "off" }, **Run.starter_columns(operator))
      expect(synced(stopped_at: 15.minutes.ago).stopped_at).to be_present
      Run.where(job_type: "power").delete_all
      expect(synced(stopped_at: 15.minutes.ago, stop_owed_for: 7).stopped_at).to be_present # a change has it on, and stops it again
      expect(synced(stopped_at: 15.minutes.ago, stop_owed_for: nil).stopped_at).to be_nil
    end

    it "isn't a new one's under its name" do
      expect(synced(power_state: "off", stopped_at: 1.minute.ago, power_seen_at: 1.minute.ago, removed_at: 1.minute.ago)).to have_attributes(power_state: "on", stopped_at: nil, power_seen_at: nil)
    end
  end

  it "keeps protection and the OS, marks instances gone from git and state as removed, and brings one back" do
    sync
    fleet = Instance.find_by!(name: "fleet")
    fleet.update!(protected: true, os: "Debian 13.2")
    json = JSON.parse(file_fixture("plan_fleet.json").read)
    json["configuration"]["root_module"]["module_calls"].delete("newbox")
    json["resource_changes"].reject! { _1["module_address"] == "module.newbox" }
    sync(with: Runs::TerraformPlan.new(json))
    expect(fleet.reload).to have_attributes(protected: true, os: "Debian 13.2")
    expect(Instance.find_by!(name: "newbox").removed_at).to be_present
    expect(Instance.current.pluck(:name)).to contain_exactly("fleet", "sandbox")
    sync
    expect(Instance.find_by!(name: "newbox").removed_at).to be_nil
  end

  it "records its disks as state holds them, and whether a VM it first sees grows its disk by itself, from its creating request (VM-ONE-SHAPE)" do
    allow(SshKeyRemoval).to receive(:made_with!)
    request = ChangeRequest.create!(root: "legacy/fleet", title: "Request newbox", kind: "request", state: "applied", merge_sha: "c" * 40, merged_at: 1.hour.ago, guest_grows_disk: true, console_key:,
                                    files: [ { "write" => { "name" => "newbox", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "otherLinux64Guest", "dns_zone" => "example.net",
                                                            "disk_label" => "disk0", "image_ovf" => "/rails/storage/images/d.ova" } } ], **ChangeRequest.requested_by(operator))
    sync
    expect(Instance.find_by!(name: "fleet")).to have_attributes(disk_label: "disk0", disk_count: 1, guest_grows_disk: false)
    expect(Instance.find_by!(name: "newbox")).to have_attributes(guest_grows_disk: true, console_key:)
    expect(SshKeyRemoval).to have_received(:made_with!).with(Instance.find_by!(name: "newbox")).once
    request.update_columns(guest_grows_disk: false)
    sync
    expect(Instance.find_by!(name: "newbox").guest_grows_disk).to be(true) # kept: only a VM it first sees takes it
    Instance.find_by!(name: "newbox").update!(removed_at: Time.current, system_disk: { "unused" => 0 })
    sync
    expect(Instance.find_by!(name: "newbox").system_disk).to be_nil
    expect(Instance.find_by!(name: "newbox").guest_grows_disk).to be(false) # seen again under a retired one's name
  end

  it "records each instance's image family: the imported six as Debian 13, a console build's from its image, the pre-promotion default as Debian 13, others unknown (ADR 0020)" do
    sync
    expect(Instance.order(:name).pluck(:name, :family)).to eq([ [ "fleet", "debian13" ], [ "newbox", nil ], [ "sandbox", "debian13" ] ])
    vm = ->(name, ovf_path) { Runs::TerraformPlan::Instance.new(name:, address: "module.#{name}", in_git: true, in_state: true, planned_action: nil, power_state: "on", num_cpus: 1, memory_mb: 2048, disk_gb: 20, ipv4: nil, dns_name: nil, guest_id: "ubuntu64Guest", drift: [], ovf_path:, network: nil, declared: nil, disk_label: "Hard disk 1", disk_count: 1) }
    build = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, **Run.starter_columns(operator))
    Image.create!(family: "ubuntu2604", version: "ubuntu2604-2026-w50", build_run: build, ova_path: "/rails/storage/images/u.ova")
    allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(default_image: { ovf_path: "/rails/storage/images/first.ova" }))
    plan = Struct.new(:instances).new([ vm.("fromimage", "/rails/storage/images/u.ova"), vm.("early", "/rails/storage/images/first.ova"), vm.("byhand", "/elsewhere/x.ova") ])
    sync(with: plan)
    expect(Instance.where(name: %w[fromimage early byhand]).pluck(:name, :family).to_h).to eq("fromimage" => "ubuntu2604", "early" => "debian13", "byhand" => nil)
    # Kept as said by hand (UBI-REQUEST), until another one is made under its name.
    byhand = Instance.find_by!(name: "byhand")
    byhand.choose_system!("debian13", actor: operator)
    sync(with: plan)
    expect(byhand.reload.family).to eq("debian13")
    byhand.update!(removed_at: Time.current)
    sync(with: plan)
    expect(byhand.reload).to have_attributes(family: nil, family_by_hand: false)
    # Its image tells better, once the console knows it.
    byhand.choose_system!("debian13", actor: operator)
    Image.create!(family: "ubuntu2604", version: "ubuntu2604-2026-w51", build_run: build, ova_path: "/elsewhere/x.ova")
    sync(with: plan)
    expect(byhand.reload).to have_attributes(family: "ubuntu2604", family_by_hand: false)
  end

  it "protects the console's own VM when it first sees it" do
    console_vm_in!
    json = { "configuration" => { "root_module" => { "module_calls" => { "console" => { "source" => "../../modules/vm" }, "lb" => { "source" => "../../modules/vm" } } } } }
    sync(tenant: "legacy/platform", with: Runs::TerraformPlan.new(json))
    expect(Instance.where(tenant: "legacy/platform").pluck(:name, :protected).to_h).to eq("console" => true, "lb" => false)
  end

  it "records the network main's file names, and the values of a file in the generated form, byte for byte (review of ACCESS-SEGMENTS part 3)" do
    values = { "name" => "fleet", "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "Hard disk 1", "fleet_agent" => true }
    literal = ->(value) { { "constant_value" => value } }
    call = { "source" => "../../modules/vm",
             "expressions" => { "name" => literal.("fleet"), "num_cpus" => literal.(1), "memory" => literal.(2048), "disk_gb" => literal.(20), "guest_id" => literal.("debian11_64Guest"), "dns_zone" => literal.("example.net"), "disk_label" => literal.("Hard disk 1"),
                                "fleet_agent" => literal.(true), "network_id" => { "references" => [ "module.placement.network_ids.public", "module.placement.network_ids", "module.placement" ] } } }
    json = { "configuration" => { "root_module" => { "module_calls" => { "fleet" => call, "sandbox" => { "source" => "../../modules/vm" } } } } }
    Dir.mktmpdir do |repo|
      path = Pathname(repo).join("tf-config/projects/fleet/instance_fleet.tf")
      FileUtils.mkdir_p(path.dirname)
      path.write(Generated::InstanceFile.new(tenant: "legacy/fleet", **values.symbolize_keys).content)
      described_class.new(run:, tenant: "legacy/fleet", plan: Runs::TerraformPlan.new(json), now: Time.current, repo: Pathname(repo)).call
      expect(Instance.find_by!(name: "fleet")).to have_attributes(network: "public", file_values: values)
      expect(Instance.find_by!(name: "sandbox")).to have_attributes(network: nil, file_values: nil)

      path.write(Generated::InstanceFile.new(tenant: "legacy/fleet", **values.symbolize_keys, moved_from: "web-1").content) # renamed (INSTANCE-RENAME)
      described_class.new(run:, tenant: "legacy/fleet", plan: Runs::TerraformPlan.new(json), now: Time.current, repo: Pathname(repo)).call
      expect(Instance.find_by!(name: "fleet").file_values).to eq(values)

      path.write(path.read.sub("Don't edit", "Do not edit")) # the header changed: not the console's form
      described_class.new(run:, tenant: "legacy/fleet", plan: Runs::TerraformPlan.new(json), now: Time.current, repo: Pathname(repo)).call
      expect(Instance.find_by!(name: "fleet").file_values).to be_nil

      path.write(Generated::InstanceFile.new(tenant: "legacy/fleet", **values.symbolize_keys).content.sub("memory      = 2048", "memory      = 2048 # by hand"))
      described_class.new(run:, tenant: "legacy/fleet", plan: Runs::TerraformPlan.new(json), now: Time.current, repo: Pathname(repo)).call
      expect(Instance.find_by!(name: "fleet").file_values).to be_nil # the body differs from what the console would write

      call["expressions"]["guest_id"] = literal.("Bad guest")
      described_class.new(run:, tenant: "legacy/fleet", plan: Runs::TerraformPlan.new(json), now: Time.current, repo: Pathname(repo)).call
      expect(Instance.find_by!(name: "fleet").file_values).to be_nil # not values the console could write

      call["expressions"]["guest_id"] = literal.("debian11_64Guest")
      zone = call["expressions"].delete("dns_zone") # a file from before VM-DNS-ZONE: its zone was var.cloudflare_zone_id
      described_class.new(run:, tenant: "legacy/fleet", plan: Runs::TerraformPlan.new(json), now: Time.current, repo: Pathname(repo)).call
      expect(Instance.find_by!(name: "fleet")).to have_attributes(network: "public", file_values: nil)
      call["expressions"]["dns_zone"] = zone
      call["expressions"]["network_id"] = { "references" => [ "module.placement.tenant_network_id", "module.placement" ] }
      path.delete
      described_class.new(run:, tenant: "legacy/fleet", plan: Runs::TerraformPlan.new(json), now: Time.current, repo: Pathname(repo)).call
      expect(Instance.find_by!(name: "fleet")).to have_attributes(network: "tenant", file_values: nil)

      # A file written since FLEET-AGENT-SERVICE has no fleet_agent line, and its values none either.
      call["expressions"].delete("fleet_agent")
      newer = values.except("fleet_agent").merge("network" => "tenant")
      path.write(Generated::InstanceFile.new(tenant: "legacy/fleet", **newer.symbolize_keys).content)
      described_class.new(run:, tenant: "legacy/fleet", plan: Runs::TerraformPlan.new(json), now: Time.current, repo: Pathname(repo)).call
      expect(Instance.find_by!(name: "fleet").file_values).to eq(newer)
    end
  end

  it "records the values of a generated file with volumes, so a resize writes them again (VOLUME-DISKS)" do
    volumes = [ { "name" => "data", "size_gb" => 10, "unit" => 1, "path" => "volumes/fleet/data.vmdk" } ]
    values = { "name" => "fleet", "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net",
               "disk_label" => "Hard disk 1", "disk_uuid" => true, "volumes" => volumes }
    literal = ->(value) { { "constant_value" => value } }
    call = { "source" => "../../modules/vm",
             "expressions" => { "name" => literal.("fleet"), "num_cpus" => literal.(1), "memory" => literal.(2048), "disk_gb" => literal.(20), "guest_id" => literal.("debian11_64Guest"),
                                "dns_zone" => literal.("example.net"), "disk_label" => literal.("Hard disk 1"), "enable_disk_uuid" => literal.(true),
                                "network_id" => { "references" => [ "module.placement.network_ids.public", "module.placement.network_ids", "module.placement" ] },
                                "volume_units" => literal.({ "data" => 1 }), "volume_paths" => { "references" => %w[vsphere_virtual_disk.fleet_data.vmdk_path vsphere_virtual_disk.fleet_data] } } }
    disk = { "address" => "vsphere_virtual_disk.fleet_data", "mode" => "managed", "type" => "vsphere_virtual_disk",
             "expressions" => { "vmdk_path" => literal.("volumes/fleet/data.vmdk"), "size" => literal.(10) } }
    json = { "configuration" => { "root_module" => { "module_calls" => { "fleet" => call }, "resources" => [ disk ] } } }
    Dir.mktmpdir do |repo|
      path = Pathname(repo).join("tf-config/projects/fleet/instance_fleet.tf")
      FileUtils.mkdir_p(path.dirname)
      path.write(Generated::InstanceFile.new(tenant: "legacy/fleet", **values.symbolize_keys).content)
      described_class.new(run:, tenant: "legacy/fleet", plan: Runs::TerraformPlan.new(json), now: Time.current, repo: Pathname(repo)).call
      expect(Instance.find_by!(name: "fleet").file_values).to eq(values)
    end
  end

  # Read back from main's file, so the next change writes each volume as it is: another value would replace its disk.
  it "records whether Terraform makes each volume's folder, for one from before and a new one" do
    volumes = [ { "name" => "data", "size_gb" => 10, "unit" => 1, "path" => "volumes/fleet/data.vmdk" }, { "name" => "logs", "size_gb" => 5, "unit" => 2, "path" => "volumes/fleet/logs.vmdk", "create_directories" => false } ]
    values = { "name" => "fleet", "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "disk_uuid" => true, "volumes" => volumes }
    literal = ->(value) { { "constant_value" => value } }
    call = { "source" => "../../modules/vm",
             "expressions" => { **{ "name" => "fleet", "num_cpus" => 1, "memory" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "enable_disk_uuid" => true,
                                    "volume_units" => { "data" => 1, "logs" => 2 } }.transform_values(&literal), "network_id" => { "references" => [ "module.placement.network_ids.public" ] },
                                "volume_paths" => { "references" => %w[vsphere_virtual_disk.fleet_data vsphere_virtual_disk.fleet_logs] } } }
    disks = { "data" => [ 10, true ], "logs" => [ 5, false ] }.map do |name, (size, makes)|
      { "address" => "vsphere_virtual_disk.fleet_#{name}", "mode" => "managed", "type" => "vsphere_virtual_disk",
        "expressions" => { "vmdk_path" => "volumes/fleet/#{name}.vmdk", "size" => size, "create_directories" => makes }.transform_values(&literal) }
    end
    file = Generated::InstanceFile.new(tenant: "legacy/fleet", **values.symbolize_keys)
    Dir.mktmpdir do |repo|
      path = Pathname(repo).join(file.path)
      FileUtils.mkdir_p(path.dirname)
      path.write(file.content)
      plan = Runs::TerraformPlan.new({ "configuration" => { "root_module" => { "module_calls" => { "fleet" => call }, "resources" => disks } } })
      described_class.new(run:, tenant: "legacy/fleet", plan:, now: Time.current, repo: Pathname(repo)).call
      found = Instance.find_by!(name: "fleet").file_values
      expect(found).to eq(values)
      expect(Generated::InstanceFile.new(tenant: "legacy/fleet", **found.symbolize_keys).content).to eq(file.content)
    end
  end

  # A requested instance's file from before cloud-init was always given its zone stays the console's own.
  it "records the values of a requested instance's file in the form from before cloud-init had its zone, and in today's" do
    values = { "name" => "web", "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.org",
               "image_ovf" => "/rails/storage/images/d.ova", "disk_label" => "disk0" }
    literal = ->(value) { { "constant_value" => value } }
    call = { "source" => "../../modules/vm",
             "expressions" => { "name" => literal.("web"), "num_cpus" => literal.(1), "memory" => literal.(2048), "disk_gb" => literal.(40), "guest_id" => literal.("debian11_64Guest"),
                                "dns_zone" => literal.("example.org"), "disk_label" => literal.("disk0"), "ovf_path" => literal.("/rails/storage/images/d.ova"),
                                "network_id" => { "references" => [ "module.placement.network_ids.public", "module.placement.network_ids", "module.placement" ] } } }
    plan = Runs::TerraformPlan.new({ "configuration" => { "root_module" => { "module_calls" => { "web" => call } } } })
    file = Generated::InstanceFile.new(tenant: "legacy/fleet", **values.symbolize_keys)
    Dir.mktmpdir do |repo|
      path = Pathname(repo).join("tf-config/projects/fleet/instance_web.tf")
      FileUtils.mkdir_p(path.dirname)
      [ file.former_body, file.body ].each do |body|
        path.write(Generated::Header.wrap(body))
        described_class.new(run:, tenant: "legacy/fleet", plan:, now: Time.current, repo: Pathname(repo)).call
        expect(Instance.find_by!(name: "web").file_values).to eq(values)
        Instance.where(name: "web").update_all(file_values: nil)
      end
    end
  end

  # FLEET-AGENT-SERVICE (review of #313): a VM's fleet-cmdb host goes when the VM does, so one requested again under the
  # name, which reuses the row, never takes it for its own.
  it "forgets a removed VM's fleet-cmdb host, and a row seen again keeps none" do
    old = Instance.create!(tenant: "legacy/fleet", name: "web", address: "module.web", in_git: true, in_state: true, fleet_host_id: 245, fleet_liveness: "online", fleet_read_at: Time.current)
    json = { "configuration" => { "root_module" => { "module_calls" => { "other" => { "source" => "../../modules/vm" } } } } }
    sync(tenant: "legacy/fleet", with: Runs::TerraformPlan.new(json))
    expect(old.reload).to have_attributes(removed_at: be_present, fleet_host_id: nil, fleet_liveness: nil, fleet_read_at: nil)
    old.update_columns(fleet_host_id: 245) # as if anything had kept it
    json["configuration"]["root_module"]["module_calls"]["web"] = { "source" => "../../modules/vm" }
    sync(tenant: "legacy/fleet", with: Runs::TerraformPlan.new(json))
    expect(old.reload).to have_attributes(removed_at: nil, fleet_host_id: nil)
  end
end
