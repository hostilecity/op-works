# Tenants (TENANTS-LIST-V2; mockup tenants-v2.html) and a tenant's page (PROJECT-PAGES, TENANT-RENAME; mockups tenant*.html).
module TenantsHelper
  # Enough of a key's fingerprint to tell it from the others, with the whole of it for the pointer.
  def short_fingerprint(fingerprint) = tag.span("#{fingerprint.first(15)}…", title: fingerprint)

  def tenant_tab = TenantPage::TABS.key?(params[:tab]) ? params[:tab] : "vms"

  # A tenant's name as every page shows it (ADR 0023 point 7): the name, and for a legacy tenant a Legacy tag (.pill.off),
  # read by a screen reader as "(Legacy)" once. tenant: a Tenant or a key (a run's or change's root, which may be a system
  # root: network, host). link: true links the name to the tenant's page, the tag outside the link, as the mockups do;
  # not one whose page went with it (a deleted new tenant's, which a change or run still names).
  def tenant_label(tenant, link: false, **link_options)
    key = tenant.is_a?(Tenant) ? tenant.key : tenant.to_s
    name = Tenants::Roots.system?(key) ? key : Tenants::Roots.name_of(key)
    legacy = Tenants::Roots.legacy?(key)
    text = legacy ? safe_join([ name, tag.span(" (Legacy)", class: "sr-only") ]) : name
    text = link_to(text, tenant_page_path(key), **link_options) if link && !Tenants::Roots.system?(key) && (tenant.is_a?(Tenant) || Tenant.exists?(key:))
    legacy ? safe_join([ text, " ", tag.span("Legacy", class: "pill off", "aria-hidden": "true") ]) : text
  end

  # The tenant's page: /tenants/<name> for a new tenant, /tenants/legacy/<name> for a legacy one. query: ?tab= and the like.
  def tenant_page_path(tenant, **query)
    key = tenant.is_a?(Tenant) ? tenant.key : tenant.to_s
    name = Tenants::Roots.name_of(key)
    Tenants::Roots.legacy?(key) ? legacy_tenant_path(name, **query) : tenant_path(name, **query)
  end

  # The Network cell of the VMs tab (mockups tenant.html, tenant-legacy.html), in place of Agent: on a tenant's network,
  # or on a legacy /24 with the way to move.
  def tenant_vm_network(instance, page)
    return safe_join([ "Tenant #{page.network_tenant.name}", tag.span("In its /28", class: "inst-sub") ], " ") if page.placed?(instance)

    network = page.legacy_network(instance)
    return safe_join([ "Not recorded", tag.span("Created before the console", class: "inst-sub") ], " ") unless network

    move = instance_path(instance, tab: "settings", anchor: "move_heading")
    sub = if MoveRequest.console_vm?(instance) then safe_join([ "Moves last, by hand, from ", link_to("Settings", move, class: "text-primary") ])
    else link_to("Move out from Settings", move, class: "text-primary")
    end
    safe_join([ "Legacy #{network} /24", tag.span(sub, class: "inst-sub") ], " ")
  end

  # Move VMs out, a legacy tenant's one action (mockup tenant-legacy.html): the first VM's move, on its Settings tab.
  # Why none of a legacy tenant's VMs can move out now, or nil (TENANT-MOVE): none left, or no new tenant ready with its
  # root written to take them.
  def tenant_move_refusal(page)
    return "#{page.tenant.label} has no instances left to move." if page.instances.empty?
    return nil if Tenant.current.networked.exists?(state: "ready", root_written: true)

    "No new tenant can take its instances yet: create one on Tenants, and move them once it's ready with its root written."
  end

  def tenant_move_out_path(page)
    first = page.to_move.first || page.instances.first
    first && instance_path(first, tab: "settings", anchor: "move_heading")
  end

  def unchecked_hand_step?(tenant) = tenant.note.to_s.start_with?(Runs::TenantUnassignJob::UNCHECKED)

  # The list with these filters and changes.
  def tenants_list_path(filters, **changes) = tenants_path(filters.merge(changes).compact)

  # A tenant's tile: [its class, its icon], by posture; a legacy tenant has none.
  TENANT_TILES = { "public" => %i[pub internet], "protected" => %i[pro shield], "private" => %i[pri lock] }.freeze

  # The 13 places as blocks, those in use first, with the same in words. Of instances on a legacy network, which has no
  # places to be free, only those there are (OVERVIEW-V2).
  PLACES = { on: %w[r running], off: %w[o off], unread: [ "o", "not read yet" ], coming: [ "o", "on the way" ] }.freeze

  def tenant_places(row)
    words = PLACES.filter_map { |state, (_, word)| "#{row.count(state)} #{word}" if row.count(state).positive? }
    blocks = row.places.first(row.room).map { PLACES.fetch(_1.state).first }
    count = row.legacy? ? pluralize(row.places.size, "instance") : "#{row.places.size} of #{row.room} places used"
    tag.span(safe_join((blocks + [ nil ] * [ row.free, 0 ].max).map { tag.i(class: _1) }), class: "slots", role: "img", "aria-label": "#{count}#{": #{words.to_sentence}" if words.any?}")
  end

  # One rail's places, for the tenant's own page.
  def rail_places(places) = tag.span(safe_join((places.first(Tenants::VM_ADDRESSES).map { PLACES.fetch(_1.state).first } + [ nil ] * [ Tenants::VM_ADDRESSES - places.size, 0 ].max).map { tag.i(class: _1) }), class: "slots", "aria-hidden": "true")

  # Under the count: what isn't simply running, then the first names.
  def tenant_names(row)
    return (row.legacy? ? "No instances left" : "Room for #{row.free}") if row.places.empty?

    first = row.names.first(3)
    more = row.names.size - first.size
    marks = { off: "off", coming: "on the way" }.filter_map { |state, word| tag.span("#{row.count(state)} #{word}", class: "o1") if row.count(state).positive? }
    safe_join([ *marks, "#{first.join(', ')}#{" and #{more} more" if more.positive?}" ], " ")
  end

  # What its instances have: [words, label], or nil when none is known.
  def tenant_reserved(row)
    gb = ->(value) { value && "#{number_with_precision(value, precision: 1, strip_insignificant_zeros: true)} GB" }
    found = [ [ row.reserved(:num_cpus), "vCPU" ], [ gb.(row.reserved(:memory_gb)), "Memory" ], [ gb.(row.reserved(:disk_gb)), "Disk" ] ]
    found.map { |value, label| [ value || "—", label ] } if found.any?(&:first)
  end

  # The status: what it is and whose, a link when it is acted on elsewhere than on the tenant's page.
  def tenant_status(row) = list_status(row.status.kind, row.status.label, detail: row.status.line, path: tenant_status_path(row))

  def tenant_status_path(row)
    case (target = row.status.target)
    when ChangeRequest then change_request_path(target)
    when :changes then tenant_page_path(row.tenant, tab: "activity")
    when :assign then tenant_page_path(row.tenant, anchor: row.tenant.stuck_rails.first&.then { "rail_#{_1.posture}" } || (row.tenant.several_rails? ? "request_refused" : "assign"))
    when :delete then tenant_page_path(row.tenant, tab: "settings", anchor: "delete")
    when :root then tenant_page_path(row.tenant, anchor: "root_heading")
    when Array then target.last ? instance_signal_path(*target) : instance_path(target.first)
    end
  end

  # A tenant's tile, for its page: its posture's, or a tenant's own for one with several rails.
  def tenant_tile(tenant) = tenant.several_rails? ? page_tile(:tenants, :blu) : page_tile(*TENANT_TILES.fetch(tenant.posture, %i[old lines]).reverse)

  # What will run in each, and who may reach it, as Create tenant asks (rails-create.html).
  RUNS = { "public" => [ "Tunnels, runners and what faces the internet", "Reached by tenants you allow, and by the internet if you open a port." ],
           "protected" => [ "Apps and services", "Reached by tenants you allow. From the internet only through a Cloudflare Tunnel." ],
           "private" => [ "Databases", "Reached only by protected tenants you allow." ] }.freeze
  # In a word or two, where a rail is chosen.
  RUNS_SHORT = { "public" => "Tunnels, runners", "protected" => "Apps and services", "private" => "Databases" }.freeze

  # Create tenant's "What this creates" for each posture (mockup tenant-new.html): its next free VLAN and /28, or nil
  # when it has none left.
  def tenant_preview(posture) = Tenant.next_free(posture)
end
