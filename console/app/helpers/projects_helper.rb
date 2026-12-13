# Projects and a project's page (PROJECT-PAGES; mockups projects.html, project*.html).
module ProjectsHelper
  def project_tab = ProjectPage::TABS.key?(params[:tab]) ? params[:tab] : "vms"

  # The state in the header and on Projects: a dot and its words, never colour alone.
  def project_state(page)
    kind, words = page.state
    tag.span(words, class: "dot-status dot-#{kind}")
  end

  # The Network cell of the VMs tab (mockup project.html), in place of Agent: in the tenant, or on a legacy /24 with the
  # way to move.
  def project_vm_network(instance, page)
    return safe_join([ "Tenant #{page.name}", tag.span("In its /28", class: "inst-sub") ], " ") if page.placed?(instance)

    network = page.legacy_network(instance)
    return safe_join([ "Not recorded", tag.span("Created before the console", class: "inst-sub") ], " ") unless network

    settings = link_to("Settings", instance_path(instance, tab: "settings", anchor: "move_heading"), class: "text-primary")
    sub = if MoveRequest.console_vm?(instance) then safe_join([ "Moves last, from ", settings ])
    elsif page.tenant.nil? then "Moves once the project has a tenant"
    elsif !page.tenant.ready? then "Moves once the tenant is ready"
    else link_to("Move from Settings", instance_path(instance, tab: "settings", anchor: "move_heading"), class: "text-primary")
    end
    safe_join([ "Legacy #{network} /24", tag.span(sub, class: "inst-sub") ], " ")
  end

  # The rail (mockup project.html), as on the instance page: each signal sums up a tab and links to it.
  ProjectSignal = Data.define(:label, :value, :detail, :level, :tab)

  def project_signals(page, rows)
    [ project_vms_signal(page), project_attention_signal(rows), project_changes_signal(page),
      ProjectSignal.new(label: "Access", value: "#{pluralize(page.access.grants_in, 'grant')} in, #{page.access.grants_out} out", detail: "Enforced by OPNsense", level: :none, tab: "access"),
      project_backups_signal(page) ]
  end

  # Who a grant lets in, in words, linking a tenant to its project's page.
  def grant_source(grant)
    case grant["from"]
    when "tenant" then safe_join([ "Tenant ", Projects.vm.include?(grant["source"]) ? link_to(grant["source"], project_path(grant["source"]), class: "text-primary") : grant["source"] ])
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

  def project_vms_signal(page)
    legacy = page.to_move.size
    ProjectSignal.new(label: "VMs", value: "#{page.tenant.vm_count} of #{Tenants::VM_ADDRESSES}", level: page.tenant.full? ? :warn : :none, tab: "vms",
                      detail: legacy.positive? ? "#{legacy} still on a legacy /24" : "All in the tenant")
  end

  def project_attention_signal(rows)
    needing = rows.select(&:attention?)
    return ProjectSignal.new(label: "Needs attention", value: "None", detail: "Every instance is fine", level: :ok, tab: "vms") if needing.empty?

    first = needing.first
    chip = first.chips.first
    detail = chip ? "#{first.instance.name}: #{chip.label.downcase} #{chip.value.downcase_first}" : "#{first.instance.name}: #{first.state.last.downcase}"
    ProjectSignal.new(label: "Needs attention", value: pluralize(needing.size, "instance"), detail:, level: needing.any? { _1.level == :fail } ? :fail : :warn, tab: "vms")
  end

  def project_changes_signal(page)
    needing = page.changes_needing_you
    return ProjectSignal.new(label: "Changes", value: "None waiting", detail: "Nothing needs you", level: :ok, tab: "activity") if needing.empty?

    detail = needing.map { "##{_1.id} #{_1.waiting_for_approval? ? 'waiting' : 'apply failed'}" }.join("; ")
    ProjectSignal.new(label: "Changes", value: "#{needing.size} #{needing.one? ? 'needs' : 'need'} you", detail:,
                      level: needing.any?(&:failed?) ? :fail : :warn, tab: "activity")
  end

  def project_backups_signal(page)
    rows = page.backups
    with = rows.select(&:policy?)
    detail = "#{with.size} of #{pluralize(rows.size, 'VM')} #{with.size == 1 ? 'has' : 'have'} a policy"
    return ProjectSignal.new(label: "Backups", value: "No policies", detail:, level: :none, tab: "backups") if with.empty?

    levels = with.map { _1.check ? BackupsHelper::KINDS.fetch(_1.check.state) : :none }
    value, level = if levels.include?(:fail) then [ "Problem", :fail ]
    elsif levels.include?(:warn) then [ "Waiting", :warn ]
    elsif levels.include?(:none) then [ "Not checked yet", :none ]
    else [ "Up to date", :ok ]
    end
    ProjectSignal.new(label: "Backups", value:, detail:, level:, tab: "backups")
  end
end
