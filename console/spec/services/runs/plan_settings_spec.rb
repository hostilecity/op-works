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
    expect(described_class::RESTARTS.keys).to eq(%w[vsphere_virtual_machine])
    settings = described_class::RESTARTS.fetch("vsphere_virtual_machine")
    expect(settings).to eq(settings.uniq)
    expect(settings).to include("firmware", "guest_id", "num_cores_per_socket", "cpu_hot_add_enabled", "memory_hot_add_enabled", "nested_hv_enabled", "scsi_type", "disk[].unit_number", "network_interface[].adapter_type")
  end
end
