# What the top bar's search shows of each thing it found (FIND-ANYTHING; mockups search-*.html): its icon, its name, one line and its page.
module SearchesHelper
  def found_link(kind, record, finder)
    name, line, path = send(:"found_#{kind}", record, finder)
    icon = { instances: :instances, tenants: :tenants, disks: :disks, changes: :activity, settings: :settings }.fetch(kind)
    link_to path do
      safe_join([ icon(icon, size: 20), tag.span(safe_join([ tag.strong(name), (tag.small(line) if line.present?) ].compact)) ])
    end
  end

  private

  def found_instances(instance, finder)
    [ instance.name, [ Tenants::Roots.label(instance.tenant), finder.hostname_of(instance) || instance.ipv4 ].compact.join(", "), instance_path(instance) ]
  end

  def found_tenants(tenant, _finder) = [ tenant.label, tenant.legacy? ? nil : "#{TenantRail.words(tenant.postures).capitalize}#{", #{tenant.cidr}" unless tenant.several_rails?}", tenant_page_path(tenant) ]

  # A system disk is its instance's; a volume says which instance has it.
  def found_disks(disk, _finder)
    return [ "System disk", [ disk.name, ("#{disk.disk_gb} GB" if disk.disk_gb) ].compact.join(", "), disks_tab_path(disk) ] if disk.is_a?(Instance)

    size = [ disk.declared_gb, disk.recorded_gb ].compact.max
    [ disk.name, [ disk.instance_name || "Not attached", ("#{size} GB" if size) ].compact.join(", "), disks_path(q: disk.name) ]
  end

  # With its number when that was typed.
  def found_changes(page, finder)
    [ page.headline, safe_join([ ("##{page.change.id}" if finder.number), change_place(page), day_time(page.change.created_at) ].compact, ", "), change_request_path(page.change) ]
  end

  def found_settings(setting, _finder) = [ setting.name, setting.line, public_send(setting.route, *setting.argument) ]
end
