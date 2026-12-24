# Tenants (TENANTS-LIST-V2; mockup tenants-v2.html) and a tenant's page (PROJECT-PAGES, TENANT-RENAME; mockups tenant*.html).
module TenantsHelper
  def tenant_tab = TenantPage::TABS.key?(params[:tab]) ? params[:tab] : "vms"

  # A tenant's name as every page shows it (ADR 0023 point 7): the name, and for a legacy tenant a Legacy tag (.pill.off),
  # read by a screen reader as "(Legacy)" once. tenant: a Tenant or a key (a run's or change's root, which may be a system
  # root: network, host). link: true links the name to the tenant's page, the tag outside the link, as the mockups do.
  def tenant_label(tenant, link: false, **link_options)
    key = tenant.is_a?(Tenant) ? tenant.key : tenant.to_s
    name = Tenants::Roots.system?(key) ? key : Tenants::Roots.name_of(key)
    legacy = Tenants::Roots.legacy?(key)
    text = legacy ? safe_join([ name, tag.span(" (Legacy)", class: "sr-only") ]) : name
    text = link_to(text, tenant_page_path(key), **link_options) if link && !Tenants::Roots.system?(key)
    legacy ? safe_join([ text, " ", tag.span("Legacy", class: "pill off", "aria-hidden": "true") ]) : text
  end

  # The tenant's page: /tenants/<name> for a new tenant, /tenants/legacy/<name> for a legacy one. query: ?tab= and the like.
  def tenant_page_path(tenant, **query)
    key = tenant.is_a?(Tenant) ? tenant.key : tenant.to_s
    name = Tenants::Roots.name_of(key)
    Tenants::Roots.legacy?(key) ? legacy_tenant_path(name, **query) : tenant_path(name, **query)
  end

  # The state in the header and on Tenants: a dot and its words, never colour alone.
  def tenant_state(page)
    kind, words = page.state
    tag.span(words, class: "dot-status dot-#{kind}")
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

  # The rail (mockup tenant.html), as on the instance page: each signal sums up a tab and links to it. No Backups signal
  # (owner, 2026-12-17): a VM's backups are in its Services signal, so Needs attention counts them.
  TenantSignal = Data.define(:label, :value, :detail, :level, :tab)

  def tenant_signals(page, rows)
    [ tenant_vms_signal(page), tenant_attention_signal(rows), tenant_changes_signal(page),
      TenantSignal.new(label: "Access", value: "#{pluralize(page.access.grants_in, 'rule')} in, #{page.access.grants_out} out", detail: "Enforced by OPNsense", level: :none, tab: "access") ]
  end

  # A tenant deletion's hand step (ACCESS-SEGMENTS part 5): OPNsense refused the unassignment, and the owner makes it.
  def unassign_by_hand?(tenant) = tenant.state == "deleting" && tenant.deletion_step == :unassign && tenant.note.present? && !tenant.unassigning?

  def unchecked_hand_step?(tenant) = tenant.note.to_s.start_with?(Runs::TenantUnassignJob::UNCHECKED)

  # The list with these filters and changes.
  def tenants_list_path(filters, **changes) = tenants_path(filters.merge(changes).compact)

  # A row's tile: [its class, its icon], by posture; a legacy tenant has none.
  TENANT_TILES = { "public" => %i[pub internet], "protected" => %i[pro shield], "private" => %i[pri lock] }.freeze

  def tenant_tile(row)
    css, name = TENANT_TILES.fetch(row.posture, %i[old lines])
    tag.span(icon(name, size: 20), class: "ico #{css}")
  end

  # The 13 places as blocks, those in use first, with the same in words. Of instances on a legacy network, which has no
  # places to be free, only those there are (OVERVIEW-V2).
  PLACES = { on: %w[r running], off: %w[o off], unread: [ "o", "not read yet" ], coming: [ "o", "on the way" ] }.freeze

  def tenant_places(row)
    words = PLACES.filter_map { |state, (_, word)| "#{row.count(state)} #{word}" if row.count(state).positive? }
    blocks = row.places.first(Tenants::VM_ADDRESSES).map { PLACES.fetch(_1.state).first }
    count = row.legacy? ? pluralize(row.places.size, "instance") : "#{row.places.size} of #{Tenants::VM_ADDRESSES} places used"
    tag.span(safe_join((blocks + [ nil ] * [ row.free, 0 ].max).map { tag.i(class: _1) }), class: "slots", role: "img", "aria-label": "#{count}#{": #{words.to_sentence}" if words.any?}")
  end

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

  STATUS_ICONS = { bad: :alert, wait: :up, warn: :warning, ok: :check, idle: :minus }.freeze

  # The status: what it is and whose, a link when it is acted on elsewhere than on the tenant's page.
  def tenant_status(row)
    status = row.status
    mark = status.kind == :run ? tag.span(class: "spin", "aria-hidden": "true") : icon(STATUS_ICONS.fetch(status.kind), size: 15)
    words = tag.span(safe_join([ status.label, (tag.small(status.detail) if status.detail) ].compact, " "))
    path = tenant_status_path(row)
    css = "stt #{status.kind}"
    path ? link_to(safe_join([ mark, words ]), path, class: css) : tag.span(safe_join([ mark, words ]), class: css)
  end

  def tenant_status_path(row)
    case (target = row.status.target)
    when ChangeRequest then change_request_path(target)
    when :changes then tenant_page_path(row.tenant, tab: "activity")
    when :assign then tenant_page_path(row.tenant, anchor: "assign")
    when :root then tenant_page_path(row.tenant, anchor: "root_heading")
    when Array then target.last ? instance_signal_path(*target) : instance_path(target.first)
    end
  end

  # Create tenant's "What this creates" for each posture (mockup tenant-new.html): its next free VLAN and /28, or nil
  # when it has none left.
  def tenant_preview(posture) = Tenant.next_free(posture)

  private

  def tenant_vms_signal(page)
    legacy = page.to_move.size
    TenantSignal.new(label: "Instances", value: "#{page.vm_count} of #{Tenants::VM_ADDRESSES}", level: page.full? ? :warn : :none, tab: "vms",
                     detail: legacy.positive? ? "#{legacy} still on a legacy /24" : "All in the tenant")
  end

  def tenant_attention_signal(rows)
    needing = rows.select(&:attention?)
    return TenantSignal.new(label: "Needs attention", value: "None", detail: "Every instance is fine", level: :ok, tab: "vms") if needing.empty?

    first = needing.first
    chip = first.chips.first
    words = chip ? chip.words.downcase_first : first.state.last.downcase
    detail = "#{first.instance.name}: #{words}"
    TenantSignal.new(label: "Needs attention", value: pluralize(needing.size, "instance"), detail:, level: needing.any? { _1.level == :fail } ? :fail : :warn, tab: "vms")
  end

  def tenant_changes_signal(page)
    needing = page.changes_needing_you
    return TenantSignal.new(label: "Changes", value: "None waiting", detail: "Nothing needs you", level: :ok, tab: "activity") if needing.empty?

    detail = needing.map { "#{ChangeTitle.new(_1).now} #{_1.waiting_for_approval? ? 'waiting' : 'needs attention'}" }.join("; ")
    TenantSignal.new(label: "Changes", value: "#{needing.size} #{needing.one? ? 'needs' : 'need'} you", detail:,
                     level: needing.all?(&:waiting_for_approval?) ? :warn : :fail, tab: "activity")
  end
end
