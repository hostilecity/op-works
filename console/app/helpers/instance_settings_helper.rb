# The Settings tab in words (SETTINGS-TAB; mockups settings-tab*.html; screen principles, owner, 2026-12-21): each
# action's button, or the short reason in its place, its one status line, and what its dialog says. Rebuild's own words
# are RebuildsHelper's. Nothing here decides anything: the requests' refusals do, again when a form is posted.
module InstanceSettingsHelper
  SETTING_WORDS = { rename: "rename", resize: "resize", rebuild: "rebuild", move: "move", rail_move: "move", retire: "retire" }.freeze

  def instance_settings = (@instance_settings ||= InstanceSettings.new(instance: @instance, rebuild: @rebuild))

  def setting_dialog_path(instance, action, **) = instance_path(instance, tab: "settings", dialog: action, **)

  # Where a dialog closes to, its card.
  def setting_card_path(instance, action) = instance_path(instance, tab: "settings", anchor: "#{action}_heading")

  # Why the card has no button, or nil: another action under way, its request's own reason, or a reboot (INSTANCE-REBOOT).
  # That one is only shown: a change opened meanwhile, or approved, waits for it (Runs::ApplyJob#take_turn!).
  def setting_blocked(action, request)
    own = setting_reason(action, request)
    busy = instance_settings.under_way
    return own || (after(instance_rebooting? ? "reboot" : (instance_power.on? ? "start" : "stop")) if busy.nil? && (instance_rebooting? || instance_powering?)) if busy.nil? || busy == action || (own&.lasting && !instance_settings.removal)

    after(SETTING_WORDS.fetch(busy))
  end

  # The request's own reason, or nil when nothing stops it, as a refused form's dialog says it too. Two others go first,
  # only in what is shown: a merged retire, whose instance would read as managed by hand, and the change that failed and
  # left the instance off.
  def setting_reason(action, request)
    own = (%i[move rail_move].include?(action) ? request.card_blocked : request.blocked) or return
    if (change = instance_settings.removal)
      return own.with(short: change.pending? && @instance.in_git ? "[Finish the open change] first" : "[Already being removed]", target: change, lasting: false)
    end
    return own if own.lasting || (change = instance_settings.left_off).nil?

    own.with(short: "[Finish the open change] first", target: change)
  end

  # The same for the System line's Choose or Change (Instance#choose_system!), which only a rebuild holds up.
  def system_blocked = (after(SETTING_WORDS.fetch(:rebuild)) if RebuildRequest.rebuild_refusal(@instance))

  def setting_offered?(action, request) = instance_settings.under_way.nil? && setting_blocked(action, request).nil?

  # A dialog is open when asked for (?dialog=) and offered, or on a refused form's answer.
  def setting_dialog?(action, request) = request.errors.any? || @confirm_name_action == action.to_s || setting_offered?(action, request)

  # The reason in a few words, linked to where it is dealt with.
  def blocked_why(instance, blocked)
    before, words, after = blocked.short.match(/\A([^\[]*)(?:\[([^\]]+)\](.*))?\z/).captures
    return before unless words

    safe_join([ before, link_to(words, blocked_path(instance, blocked.target)), after ])
  end

  # A status line's words for Resize, Move and Retire while under way.
  def setting_progress(status)
    if status.state == :waiting
      return "Part of the rename is done. The rest is ready for your approval" if status.action == :rename && !status.change.untouched?

      return "#{SETTING_WORDS.fetch(status.action).capitalize} is ready for your approval"
    end

    return renaming_words(status) if status.action == :rename

    doing = { resize: "Resizing…", move: "Moving to #{status.change.target_label}…", retire: "Retiring…" }.fetch(status.action) { "Moving to the #{status.change.rail_to} rail…" }
    status.state == :proposing ? "#{doing} getting ready" : doing
  end

  # A change whose run was lost before it started, which after a restore may have run (ChangeRequest#start_lost?).
  def lost_words(what) = "The console lost track of #{what}: it may be done already."

  # A failed Resize, Move or Retire in one sentence: what state it left the instance in.
  def setting_failure(instance, status)
    change = status.change
    name = instance.name
    return lost_words("the #{SETTING_WORDS.fetch(status.action)}") if (status.unchanged? || change.untouched?) && change.start_lost?
    return "The rename didn't start. #{name} is unchanged." if status.action == :rename && (status.unchanged? || change.untouched?)
    return "The #{SETTING_WORDS.fetch(status.action)} failed. #{name} was not changed." if status.unchanged?

    case status.action
    when :rename then rename_failure(change)
    when :resize then "The resize failed, and #{name} may be off."
    when :rail_move then rail_move_failure(name, change)
    when :retire then "The retire failed partway, and #{name} may be gone."
    else move_failure(name, change)
    end
  end

  # What a rename interrupts for a while, or nil: "app.example.net and access rules for web-1 are interrupted briefly".
  def rename_interrupts(rename) = RenameRequest.interrupts(rename.hostnames, rules: rename.rules.any?, name: rename.instance.name)

  # "2 vCPU · 4 GB", or nil when it isn't known.
  def size_words(size) = size[:vcpus] && size[:memory_gb] ? "#{size[:vcpus]} vCPU · #{size[:memory_gb]} GB" : nil

  # Whether a protected instance can't take a catalog size, which would shrink it.
  def shrinks?(resize, type)
    current = resize.current
    type.vcpus < current[:vcpus] || type.memory_gb < current[:memory_gb]
  end

  # The size the Resize dialog picks: the one asked for, or its own when that one would shrink a protected instance.
  def resize_choice(resize)
    asked = resize.instance_type
    return resize.size unless resize.instance.protected && asked && shrinks?(resize, asked)

    current = resize.current
    InstanceType.by_size.find { _1.vcpus == current[:vcpus] && _1.memory_gb == current[:memory_gb] }&.id&.to_s || SizeFields::CUSTOM
  end

  # Where PostgreSQL's data may be on an instance that can't be reached to finish its move (MOUNT-MOVE), and what the retire
  # does to each disk: "on the system disk, which is deleted, or on orders, which is kept".
  def unfinished_move_words(move)
    disks = move.data_move.values_at("from", "to").map { "on #{DataMovePage.disk(_1)}, which is #{_1 ? 'kept' : 'deleted'}" }
    "The move of PostgreSQL's data didn't finish. The data may be #{disks.join(', or ')}."
  end

  # "a, b and c", as the dialogs' lines join names.
  def and_list(items) = items.to_sentence(last_word_connector: " and ")

  # "github_web on 443 and dns on 53/udp": TCP goes without saying.
  def egress_list(egress) = and_list(egress.map { |e| "#{e['alias']} on #{e['ports']}#{"/#{e['protocol'].downcase}" unless e['protocol'].casecmp?('tcp')}" })

  # What a move keeps besides the name: "Disk, services and backups", with only what it has.
  def move_kept(instance, move) = and_list([ "Disk", ("services" if move.services&.any?), ("backups" if move.services&.backup_policy?) ].compact)

  # Every access change a move into its target makes, one line each (TENANT-MOVE, ADR 0024).
  def move_access_changes(instance, move)
    name = instance.name
    target = move.target.name
    gains, = move.target_egress
    grants, neighbours = move.same_network
    [ ("Every instance in #{target} can reach #{egress_list(gains)}, as #{name} does now." if gains.any? && move.target_vms.any?),
      ("#{access_tenant_name(instance)} can no longer reach #{egress_list(move.egress_lost)}." if move.egress_lost.any?),
      neighbours_line(name, neighbours),
      ("#{target} has no web access out until you add a rule." if move.web_egress_warning),
      ("From the #{move.legacy_network} network, only #{and_list(grants)} on #{name} can be reached." if grants.any?),
      grants_lost_line(instance, move),
      ("Rules for #{name} can take up to 10 minutes to follow its new address." if move.access_before.to_h["grants"].present?) ].compact
  end

  # What a retire takes with it besides the instance and its system disk, one line each.
  def retire_also_removed(instance, retire)
    tenant = access_tenant_name(instance)
    hostnames = retire.tunnel_hostnames
    gone = retire.rules_removed
    rule = ->(r) { link_to("rule for #{TenantAccessRequest.source_label(r)}", tenant_access_url(retire.rules_tenant, anchor: "rule-#{r['id']}"), class: "text-primary") }
    [ ("Its Cloudflare Tunnel#{": #{and_list(hostnames)} #{hostnames.one? ? 'stops' : 'stop'} working" if hostnames.any?}" if retire.tunnel?),
      (access_control_line(instance) if AccessControl.new(instance).installed?),
      *gone.map { |r| safe_join([ "#{tenant}'s ", rule.(r), ", left with no instance" ]) },
      *(retire.rules_losing - gone).map { |r| safe_join([ "Its place in #{tenant}'s ", rule.(r) ]) },
      ("#{tenant}'s access out to #{egress_list(retire.tenant_egress)}, for every instance in it; add it to another one afterwards" if retire.tenant_egress.any?),
      ("Its host in Fleet Security" if instance.fleet_host_id) ].compact
  end

  private

  def after(what) = Blocked.new(message: nil, short: "After the #{what}")

  # The tenant whose rules and egress cover it: the one whose network it is on.
  def access_tenant_name(instance) = Tenant.by_key(instance.tenant)&.network_tenant&.name || Tenants::Roots.name_of(instance.tenant)

  # Its hostnames lose their sign-in with it.
  def access_control_line(instance)
    hostnames = AccessControl.new(instance).hosts.map(&:hostname).sort
    hostnames.any? ? "Its Cloudflare Access: the sign-in for #{and_list(hostnames)}" : "Its Cloudflare Access"
  end

  # What it is at once the instance has its new name: the first that this rename has left.
  def renaming_words(status)
    change = status.change
    doing = change.name_changes? ? "Renaming" : "Changing its DNS name"
    left = if change.rename_step == "renamed" then "access rules"
    elsif change.rename_applied? && change.left_tunnels.any? then "public hostnames"
    elsif change.rename_applied? && change.hostname_left? then "hostname"
    end
    return "#{doing}… #{left}" if left

    "#{doing}#{" to #{change.instance_name}" if change.name_changes?}…#{' getting ready' if status.state == :proposing}"
  end

  # A rename that stopped after its merge, by the last step done, or what is left of one that is applied.
  def rename_failure(change)
    done = change.name_changes? ? "Renamed" : "It has its new DNS name"
    return "The rename stopped partway, and #{change.renamed_from} may be renamed only in part." unless change.rename_step
    return "#{done}, but its access rules may not work." unless change.rename_left?

    left = [ ("#{and_list(change.left_hostnames)} may not work" if change.left_tunnels.any?), ("its hostname is still #{change.other_hostname}" if change.other_hostname) ].compact
    left << "its hostname isn't finished" if left.empty?
    "#{done}, but #{left.join(' and ')}."
  end

  def rail_move_failure(name, change)
    return "#{name} runs on the #{change.rail_to} rail, but what is new there may not be open yet." if change.move_step == "dns"

    "The move to the #{change.rail_to} rail stopped partway, and #{name} may be unreachable."
  end

  def move_failure(name, change)
    target = change.target_label
    return lost_words("the move") if change.move_step.nil? && change.start_lost?
    return "The move to #{target} failed. #{name} was not changed." if change.move_step.nil? && change.move_target_state == []
    return "#{name} is in #{target}, but the move did not finish." if change.move_step == "dns"

    "The move to #{target} stopped partway, and #{name} may be unreachable."
  end

  def neighbours_line(name, neighbours)
    return if neighbours.empty?
    return "#{neighbours.sole} and #{name} need a rule to reach each other." if neighbours.one?

    "#{name} and each of #{and_list(neighbours)} need a rule to reach each other."
  end

  # Rules from its tenant on other instances, or on other tenants (MoveRequest#grants_from_source).
  def grants_lost_line(instance, move)
    on = move.grants_from_source.map { _1.delete_prefix("tenant ").delete_suffix("'s rules") }
    "Rules that let #{access_tenant_name(instance)} reach #{and_list(on)} no longer cover #{instance.name}." if on.any?
  end

  # Where a reason is dealt with (Blocked#target).
  def blocked_path(instance, target)
    case target
    when :disks then instance_path(instance, tab: "disks")
    when :network then instance_path(instance, anchor: "network_heading")
    when :images then images_path
    when :services then instance_path(instance, tab: "services")
    when :runner then instance_path(instance, tab: ServiceCatalog::RUNNER)
    when :tunnel then instance_path(instance, tab: ServiceCatalog::TUNNEL)
    when :access_control then instance_path(instance, tab: AccessControl::SERVICE)
    when :integrations then integrations_path
    when :vm_access then edit_integration_path("vm_access")
    when :tenants then tenants_path
    when :new_tenant then new_tenant_path
    when Array then tenant_page_path(target.last, **(target.first == :access ? { tab: "access" } : {}))
    when String then target
    when Run then run_path(target)
    else change_request_path(target)
    end
  end
end
