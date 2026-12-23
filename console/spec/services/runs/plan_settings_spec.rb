require "rails_helper"

# The providers' settings a change's summary goes by (CHANGE-PAGE): read from their source at the versions the roots lock.
RSpec.describe Runs::PlanSettings do
  it "was last checked against the provider versions every root locks: read their new source before moving one here" do
    files = Rails.root.join("../tf-config").glob("**/.terraform.lock.hcl").reject { _1.to_s.include?("/.terraform/") }
    locked = files.flat_map { |file| file.read.scan(/provider "registry\.terraform\.io\/([^"]+)" \{\s+version\s+= "([^"]+)"/) }.uniq
    # hashicorp/random isn't checked: a tunnel's own change locks it, in any 3.x, and random_bytes has the one setting.
    locked.select! { |provider, _| described_class::VERSIONS.key?(provider) }
    expect(locked).to match_array(described_class::VERSIONS.to_a)
  end

  # In the new source, look again for every getWithRestart, getBoolWithRestart, GetWithRestart, SetRestart and
  # reboot_required, and what NormalizeBus reads: a setting missing here restarts a VM with nobody asked.
  it "lists what vsphere 2.12.0 shuts a running VM down for" do
    expect(described_class::VERSIONS.fetch("hashicorp/vsphere")).to eq("2.12.0")
    expect(described_class::RESTARTS).to eq("vsphere_virtual_machine" => %w[
      num_cpus num_cores_per_socket memory cpu_hot_add_enabled cpu_hot_remove_enabled memory_hot_add_enabled guest_id alternate_guest_name firmware
      hardware_version efi_secure_boot_enabled enable_disk_uuid enable_logging hv_mode ept_rvi_mode nested_hv_enabled vbs_enabled vvtd_enabled
      cpu_performance_counters_enabled swap_placement_policy tools_upgrade_policy run_tools_scripts_after_power_on run_tools_scripts_after_resume
      run_tools_scripts_before_guest_standby run_tools_scripts_before_guest_shutdown run_tools_scripts_before_guest_reboot extra_config vapp pci_device_id
      scsi_type scsi_bus_sharing scsi_controller_count sata_controller_count ide_controller_count nvme_controller_count disk[].disk_mode disk[].write_through
      disk[].disk_sharing disk[].unit_number disk[].controller_type network_interface[].adapter_type network_interface[].physical_function
    ])
  end
end
