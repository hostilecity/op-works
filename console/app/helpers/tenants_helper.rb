# Tenants and a tenant's page (PROJECT-PAGES, TENANT-RENAME; mockups tenants.html, tenant*.html).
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
  # nil when it has no VM left to move.
  # Why none of a legacy tenant's VMs can move out now, or nil (MoveRequest#refusal's reasons for the whole tenant):
  # none left; no new tenant to take them until TENANT-MOVE; or the new tenant of its name isn't ready or its root isn't
  # written (TENANT-CREATE).
  def tenant_move_refusal(page)
    target = page.network_tenant
    if page.instances.empty? then "#{page.tenant.label} has no VMs left to move."
    elsif target.nil? then "Moving VMs into a new tenant arrives with TENANT-MOVE: no new tenant holds this legacy tenant's VMs yet."
    elsif page.placed.empty? then "#{page.tenant.label}'s root no longer looks up tenant #{target.name}'s port group (TENANT-CREATE's hand edit): its VMs move into a new tenant with TENANT-MOVE."
    elsif page.to_move.empty? then "Every VM left is on tenant #{target.name}'s network already; moving one into #{target.name}'s own root arrives with TENANT-MOVE."
    elsif !target.ready? then "Tenant #{target.name} isn't ready yet, so no VM moves onto its network; moving into another new tenant arrives with TENANT-MOVE."
    elsif !target.root_written? then "Tenant #{target.name}'s VM root isn't written yet (TENANT-CREATE), so no VM moves into it; moving into another new tenant arrives with TENANT-MOVE."
    end
  end

  def tenant_move_out_path(page)
    first = page.to_move.first || page.instances.first
    first && instance_path(first, tab: "settings", anchor: "move_heading")
  end

  # The rail (mockup tenant.html), as on the instance page: each signal sums up a tab and links to it.
  TenantSignal = Data.define(:label, :value, :detail, :level, :tab)

  def tenant_signals(page, rows)
    [ tenant_vms_signal(page), tenant_attention_signal(rows), tenant_changes_signal(page),
      TenantSignal.new(label: "Access", value: "#{pluralize(page.access.grants_in, 'grant')} in, #{page.access.grants_out} out", detail: "Enforced by OPNsense", level: :none, tab: "access"),
      tenant_backups_signal(page) ]
  end

  # Who a grant lets in, in words, linking a tenant to its page.
  def grant_source(grant)
    case grant["from"]
    when "tenant"
      source = grant["source"].to_s
      safe_join([ "Tenant ", Tenant.current.networked.exists?(key: source) ? link_to(source, tenant_path(source), class: "text-primary") : source ])
    when "network" then "Legacy #{grant['source']} /24"
    when "instance" then "#{grant['source']}, on the legacy #{grant['source_network'] || 'unknown'} /24"
    else "The internet, WAN port #{grant['wan_port']}"
    end
  end

  # A tenant deletion's hand step (ACCESS-SEGMENTS part 5): OPNsense refused the unassignment, and the owner makes it.
  def unassign_by_hand?(tenant) = tenant.state == "deleting" && tenant.deletion_step == :unassign && tenant.note.present? && !tenant.unassigning?

  def unchecked_hand_step?(tenant) = tenant.note.to_s.start_with?(Runs::TenantUnassignJob::UNCHECKED)

  # Create tenant's "What this creates" for each posture (mockup tenant-new.html): its next free VLAN and /28, or nil
  # when it has none left.
  def tenant_preview(posture) = Tenant.next_free(posture)

  private

  def tenant_vms_signal(page)
    legacy = page.to_move.size
    TenantSignal.new(label: "VMs", value: "#{page.vm_count} of #{Tenants::VM_ADDRESSES}", level: page.full? ? :warn : :none, tab: "vms",
                     detail: legacy.positive? ? "#{legacy} still on a legacy /24" : "All in the tenant")
  end

  def tenant_attention_signal(rows)
    needing = rows.select(&:attention?)
    return TenantSignal.new(label: "Needs attention", value: "None", detail: "Every instance is fine", level: :ok, tab: "vms") if needing.empty?

    first = needing.first
    chip = first.chips.first
    detail = chip ? "#{first.instance.name}: #{chip.label.downcase} #{chip.value.downcase_first}" : "#{first.instance.name}: #{first.state.last.downcase}"
    TenantSignal.new(label: "Needs attention", value: pluralize(needing.size, "instance"), detail:, level: needing.any? { _1.level == :fail } ? :fail : :warn, tab: "vms")
  end

  def tenant_changes_signal(page)
    needing = page.changes_needing_you
    return TenantSignal.new(label: "Changes", value: "None waiting", detail: "Nothing needs you", level: :ok, tab: "activity") if needing.empty?

    detail = needing.map { "##{_1.id} #{_1.waiting_for_approval? ? 'waiting' : 'apply failed'}" }.join("; ")
    TenantSignal.new(label: "Changes", value: "#{needing.size} #{needing.one? ? 'needs' : 'need'} you", detail:,
                     level: needing.any?(&:failed?) ? :fail : :warn, tab: "activity")
  end

  def tenant_backups_signal(page)
    rows = page.backups
    with = rows.select(&:policy?)
    detail = "#{with.size} of #{pluralize(rows.size, 'VM')} #{with.size == 1 ? 'has' : 'have'} a policy"
    return TenantSignal.new(label: "Backups", value: "No policies", detail:, level: :none, tab: "backups") if with.empty?

    levels = with.map { _1.check ? BackupsHelper::KINDS.fetch(_1.check.state) : :none }
    value, level = if levels.include?(:fail) then [ "Problem", :fail ]
    elsif levels.include?(:warn) then [ "Waiting", :warn ]
    elsif levels.include?(:none) then [ "Not checked yet", :none ]
    else [ "Up to date", :ok ]
    end
    TenantSignal.new(label: "Backups", value:, detail:, level:, tab: "backups")
  end
end
