# The plans of a move's three roots (TENANT-MOVE), as terraform show -json gives them, in the shapes VM-ONE-SHAPE's
# spike step 7 (#239) recorded for an import into the one shape: the VM imported with no change but its card, and the
# record imported with an in-place update of content (the same address) and allow_overwrite, which the import doesn't
# read back. The owner's TENANT-MOVE spike (tf-config/test-moves/) records them again; these stand in until then.
module MovePlans
  RECORD_ID = "#{'0123456789abcdef' * 2}/#{'fedcba9876543210' * 2}".freeze

  def resource_change(address, type, actions, before: nil, after: nil, unknown: {}, importing: nil)
    module_address = address[/\Amodule\.[^.]+/]
    change = { "actions" => actions, "before" => before, "after" => after, "after_unknown" => unknown }
    change["importing"] = importing if importing
    { "address" => address, "module_address" => module_address, "mode" => "managed", "type" => type, "name" => address.split(".").last[/\A[^\[]+/], "change" => change }
  end

  def plan_document(changes, calls: {}, prior: [])
    { "format_version" => "1.2", "resource_changes" => changes, "configuration" => { "root_module" => { "module_calls" => calls } },
      "prior_state" => { "values" => { "root_module" => { "resources" => [ { "address" => "data.vsphere_network.a", "mode" => "data", "type" => "vsphere_network", "values" => { "id" => "net-legacy", "name" => "Public Network" } }, { "address" => "data.vsphere_network.b", "mode" => "data", "type" => "vsphere_network", "values" => { "id" => "net-ci", "name" => "t_ci" } } ], "child_modules" => prior } } } }
  end

  def empty_plan = plan_document([])

  def move_vm_values(name = "sandbox", network: "net-legacy", label: "Hard disk 1", size: 20)
    { "name" => name, "num_cpus" => 1, "memory" => 2048, "guest_id" => "debian11_64Guest", "default_ip_address" => "10.28.0.22",
      "network_interface" => [ { "network_id" => network, "adapter_type" => "vmxnet3", "mac_address" => "00:50:56:aa:bb:cc" } ],
      "disk" => [ { "label" => label, "size" => size, "io_share_count" => 1000 } ] }
  end

  # The target's plan. imports: which of :vm and :record it imports (the first plan imports both); card: whether the VM's
  # card moves (false: already on the port group); vm and record: replace the change's actions.
  def move_target_plan(name = "sandbox", imports: %i[vm record], card: true, record_id: RECORD_ID, vm_after: nil, record_after: nil, extra: [])
    before = move_vm_values(name)
    after = vm_after || before.except("default_ip_address").merge("network_interface" => [ before["network_interface"].first.merge("network_id" => card ? "net-ci" : "net-legacy") ])
    vm = resource_change("module.#{name}.vsphere_virtual_machine.this", "vsphere_virtual_machine", card || vm_after ? %w[update] : %w[no-op],
                         before:, after:, unknown: { "default_ip_address" => true, "network_interface" => [ { "mac_address" => false } ] },
                         importing: (imports.include?(:vm) ? { "id" => "/ha-datacenter/vm/#{name}" } : nil))
    record_before = { "name" => "#{name}-vm", "type" => "A", "ttl" => 3600, "zone_id" => record_id.split("/").first, "content" => nil, "allow_overwrite" => nil }
    record = resource_change("module.#{name}.cloudflare_record.this[0]", "cloudflare_record", %w[update],
                             before: record_before, after: record_after || record_before.merge("content" => "10.28.0.22", "allow_overwrite" => false), unknown: { "modified_on" => true },
                             importing: (imports.include?(:record) ? { "id" => record_id } : nil))
    plan_document([ vm, record, *extra ], calls: { name => { "source" => "../../modules/vm" } })
  end

  # The source's plan: module.<vm> forgotten, nothing destroyed.
  def move_source_plan(name = "sandbox", address_now: "10.28.0.22", extra: [])
    forgets = [ "module.#{name}.vsphere_virtual_machine.this", "module.#{name}.cloudflare_record.this[0]" ].map do |address|
      resource_change(address, address.include?("cloudflare") ? "cloudflare_record" : "vsphere_virtual_machine", %w[forget], before: address.include?("cloudflare") ? { "name" => "#{name}-vm", "content" => address_now } : { "name" => name })
    end
    plan_document(forgets + extra)
  end

  # The network project's plan: an egress rule moved onto the target's interface, and one the target already holds deleted.
  def move_network_plan(name = "sandbox", moved: [ "e000001" ], dropped: [], interface: "opt9", extra: [])
    rule = ->(id) { "module.access_#{name}.opnsense_firewall_filter.egress[\"#{id}\"]" }
    changes = moved.map do |id|
      resource_change(rule.(id), "opnsense_firewall_filter", %w[update], before: { "interface" => { "interface" => [ "opt2" ] } }, after: { "interface" => { "interface" => [ interface ] } })
    end
    changes += dropped.map { resource_change(rule.(_1), "opnsense_firewall_filter", %w[delete], before: { "interface" => { "interface" => [ "opt2" ] } }) }
    plan_document(changes + extra)
  end

  # The targeted plan of the record's new address (step 4).
  def move_dns_plan(name = "sandbox", extra: [])
    record = resource_change("module.#{name}.cloudflare_record.this[0]", "cloudflare_record", %w[update], before: { "content" => "10.28.0.22" }, after: { "content" => "10.27.192.3" })
    plan_document([ record, *extra ])
  end
end

RSpec.configure { |config| config.include MovePlans }
