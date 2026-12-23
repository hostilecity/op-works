# A rename (INSTANCE-RENAME) of web-1 to shop-1 in the new tenant shop, with what names it, and its plans as terraform show
# -json gives them: the VM moved and updated in its name, as the hand test of 2026-12-22 found it.
module Renames
  VOLUME = "volumes/web-1/data.vmdk".freeze

  def rename_values(name = "web-1", **over)
    { "name" => name, "network" => "tenant", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "image_ovf" => "/rails/storage/images/debian13-1.0.0.ova",
      "disk_label" => "disk0", "disk_uuid" => true, "mac_address" => "00:50:56:00:00:01", "volumes" => [ { "name" => "data", "size_gb" => 10, "unit" => 1, "path" => VOLUME } ] }.merge(over.transform_keys(&:to_s))
  end

  # The instance, running, with its file on main as a plan read it.
  def rename_instance!(name = "web-1", tenant: "shop", values: rename_values(name), **attributes)
    label = values["dns_name"] || "#{name}-vm"
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", num_cpus: 2, memory_mb: 4096, disk_gb: 40, disk_count: 2, disk_label: "disk0", network: "tenant",
                     dns_name: "#{label}.example.net", ipv4: "192.0.2.10", file_values: values, observed_at: Time.current, **attributes)
  end

  def services!(tenant, name, services, state: "generated")
    InstanceService.create!(tenant:, name:, state:, services:, commit_sha: "a" * 40, synced_at: Time.current)
  end

  def route(hostname, vm) = { "hostname" => hostname, "vm" => vm, "port" => 443, "scheme" => "https" }

  def tunnel_services(*routes) = { "cloudflare_tunnel" => { "tunnel_name" => "edge", "routes" => routes } }

  # A tenant's access file on main, from a merged change: a rule on web-1's https, and one from another tenant's instance.
  def rules!(tenant = "shop", vms: { "web-1" => { "host" => "web-1-vm.example.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } }, rules: nil)
    rules ||= [ { "id" => "r000001", "from" => "network", "source" => "public", "targets" => [ { "id" => "t000001", "vm" => "web-1", "port" => "https" } ] } ]
    state = Generated::TenantAccessFile.new(tenant:, state: { "tenant" => tenant, "vms" => vms, "rules" => rules, "egress" => [] }).state
    ChangeRequest.create!(root: "network", kind: "access", title: "Rules of #{tenant}", files: [ { "tenant_access" => { "tenant" => tenant, "state" => state } } ], state: "applied", merge_sha: "c" * 40, merged_at: 1.day.ago,
                          **ChangeRequest.requested_by(Audit::SYSTEM))
  end

  def vm_access!
    allow(Integration).to receive(:for).and_call_original
    allow(Integration).to receive(:for).with("vm_access").and_return(instance_double(Integration, set_up?: true, settings: { "user" => "engineer" }))
  end

  # The change as RenameRequest makes it, saved without a run.
  def rename_change!(instance, name: "shop-1", dns_label: nil, **attributes)
    form = RenameRequest.new(instance:, name:, dns_label:)
    raise form.errors.full_messages.to_sentence unless form.valid?

    ChangeRequest.create!(root: instance.tenant, kind: "rename", title: form.title, files: form.files, renamed_from: instance.name, rename_facts: form.facts, **ChangeRequest.requested_by(Audit::SYSTEM), **attributes)
  end

  def moved(change, from) = change.merge("previous_address" => from)

  # The tenant's plan. vm, record: what each would be, over what a rename does; nil leaves it out. extra: more changes.
  def rename_plan(old = "web-1", new = "shop-1", dns: %w[web-1-vm shop-1-vm], vm: {}, record: {}, extra: [], outputs: nil, **rest)
    changes = []
    renamed = old != new
    before = old_vm(old, volumes: [ VOLUME ])
    if vm
      change = planned("module.#{new}.vsphere_virtual_machine.this", renamed ? "update" : "no-op", before:, after: before.merge("name" => new), **vm)
      changes << (renamed ? moved(change, "module.#{old}.vsphere_virtual_machine.this") : change)
    end
    if record
      was, now = dns
      change = if was == now then planned("module.#{new}.cloudflare_record.this[0]", "no-op", before: record_of(was), after: record_of(was))
      else planned("module.#{new}.cloudflare_record.this[0]", %w[delete create], before: held_record(was), after: record_of(now).except("value"),
                   unknown: { "id" => true, "hostname" => true, "value" => true }, **record)
      end
      changes << (renamed ? moved(change, "module.#{old}.cloudflare_record.this[0]") : change)
    end
    if renamed
      changes << moved(planned("module.#{new}.terraform_data.rebuild", "no-op", before: { "input" => nil }, after: { "input" => nil }), "module.#{old}.terraform_data.rebuild")
      outputs ||= { "#{old}-ipv4" => { "actions" => %w[delete], "before" => "192.0.2.10" }, "#{new}-ipv4" => { "actions" => %w[create], "after" => "192.0.2.10" } }
    end
    plan_of(*changes, *extra, outputs: outputs || {}, held: { "vsphere_virtual_disk.web-1_data" => volume_file(VOLUME, 10) }, **rest)
  end

  def record_of(label) = record(label, content: "192.0.2.10")

  # A record as state has it once the provider has read it from Cloudflare: what its file leaves out is "", false or [].
  def held_record(label) = record_of(label).merge("id" => "r1", "hostname" => "#{label}.example.net", "comment" => "", "proxied" => false, "tags" => [])

  # The network project's: web-1's aliases moved and renamed, and the rule on it.
  def rename_rules_plan(old = "web-1", new = "shop-1", dns: %w[web-1-vm.example.net shop-1-vm.example.net], extra: [], hosts: {}, filter: {})
    file = Generated::TenantAccessFile
    on = "module.access_tenant_shop.opnsense_firewall"
    host = moved(planned(%(#{on}_alias.hosts["#{new}"]), "update", before: firewall_alias(file.host_alias(old), dns.first), after: firewall_alias(file.host_alias(new), dns.last, description: "opw shop host #{new}").merge(hosts),
                         unknown: { "ip_protocol" => true }), %(#{on}_alias.hosts["#{old}"]))
    port = moved(planned(%(#{on}_alias.ports["#{new}/https"]), "update", before: firewall_alias(file.port_alias(old, "https"), "443", type: "port"), after: firewall_alias(file.port_alias(new, "https"), "443", type: "port")),
                 %(#{on}_alias.ports["#{old}/https"]))
    rule = planned(%(#{on}_filter.targets["t000001"]), "update", before: firewall_rule(to: file.host_alias(old), port: file.port_alias(old, "https")),
                                                                 after: firewall_rule(to: file.host_alias(new), port: file.port_alias(new, "https"), description: "opw shop rule").merge(filter))
    plan_of(host, port, rule, *extra)
  end
end

RSpec.configure { |config| config.include Renames }
