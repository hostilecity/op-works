# The seven VMs from before the console, with the values VM-DNS-ZONE's and VM-ONE-SHAPE's conversions rendered them
# from, for the specs of those conversions. Their files are rendered here from these values, never read from main's
# tf-config: the console commits to those files itself (a resize, a retire, a move), so a spec that read them would
# break on the owner's next change.
module SevenVms
  VALUES = {
    %w[fleet fleet] => { "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "fleet_agent" => true },
    %w[fleet sandbox] => { "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "fleet_agent" => false },
    %w[homealert security] => { "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "fleet_agent" => true },
    %w[platform console] => { "network" => "protected", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 60, "fleet_agent" => true },
    %w[platform lb] => { "network" => "protected", "num_cpus" => 1, "memory_mb" => 1024, "disk_gb" => 20, "dns_name" => "lb", "fleet_agent" => false },
    %w[shadetree shadetree] => { "network" => "public", "num_cpus" => 1, "memory_mb" => 4096, "disk_gb" => 40, "fleet_agent" => false },
    %w[shadetree stg-shadetree] => { "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "fleet_agent" => false }
  }.freeze

  module_function

  # Each VM's generated file in today's form (its zone by name, the one modules/vm, its disk's label), by path.
  def files
    VALUES.to_h do |(legacy, name), values|
      file = Generated::InstanceFile.new(tenant: "legacy/#{legacy}", name:, guest_id: "debian11_64Guest", dns_zone: "hostilecity.net", disk_label: "Hard disk 1",
                                         **values.symbolize_keys)
      [ file.path, file.content ]
    end
  end

  def paths = files.keys.sort

  def content(path) = files.fetch(path)
end
