# Rename an instance and its DNS name (INSTANCE-RENAME, FR-2.2, FR-2.3; mockups settings-rename*.html): in vSphere, DNS and
# the console, and the server's own hostname. One change of kind rename, in one commit, with every file that names it
# (RenameChange has the list). The instance keeps running, with its address, volumes and backups.
#
# The DNS name follows the new name unless another is typed, and may change alone: as <name>-vm for an instance whose DNS
# name ends so today, and as the name itself for any other (HOSTNAME-FIELD). The old one goes at once.
#
# Its backups keep their folder in the bucket, named for the instance's first name, and so their passphrase: the services
# file says it from the rename on (backup_agent's folder), and no other instance may take that name meanwhile.
#
# Refused, with the reason in place of the button or under its field, when it is asked for, again under the request lock,
# at approval and before the merge (RenameChange#rename_refusal). Whether the zone has a record of the new DNS name only
# the worker can ask, from Cloudflare: looked up in DNS here, a "no such name" would be remembered, and rules and tunnels
# could miss the new record for as long.
class RenameRequest
  include ActiveModel::Model
  include BlocksSetting

  # A DNS label's most, so a name longer than 60 needs a DNS name of its own.
  LABEL_MAX = 63

  attr_reader :instance, :name, :dns_label

  validate :renamable
  validate :name_fits, if: -> { errors.none? && name_changes? }
  validate :dns_label_fits, if: -> { errors[:base].none? && dns_changes? }
  validate :something_changes, if: -> { errors.none? }

  # name and dns_label: as typed; nil shows what it has. A blank DNS name follows the name. change: the rename itself, when
  # it is checked again, which its own open change doesn't refuse.
  # dns_shown: the DNS name the form had, when nothing says that it was edited: one left as it was follows the name.
  def initialize(instance:, name: nil, dns_label: nil, change: nil, dns_shown: nil)
    @instance = instance
    @name = name.nil? ? instance.name : name.to_s.strip.downcase
    @dns_label = dns_label.nil? && name.nil? ? old_label : (dns_label.to_s.strip.downcase.presence || "#{@name}#{suffix}")
    @dns_label = suggested_label if dns_shown.present? && dns_shown == @dns_label
    @change = change
    super()
  end

  # What is interrupted for a while when the DNS name changes, or nil: the public hostnames that reach it, and what its
  # rules let in, each until it follows the new name.
  def self.interrupts(hostnames, rules:, name:)
    what = [ *hostnames, *("access rules for #{name}" if rules) ]
    return if what.empty?

    words = "#{what.to_sentence(last_word_connector: ' and ')} #{what.one? && !rules ? 'is' : 'are'} interrupted briefly"
    hostnames.any? ? words : words.upcase_first
  end

  def generated_values
    return @generated_values if defined?(@generated_values)

    @generated_values = ChangeRequest.generated_values(instance)
  end

  # What it has now, as main's file says: the record's name, its zone, and the two together.
  def old_label = generated_values.to_h["dns_name"] || "#{instance.name}-vm"

  # The DNS name that goes with the name: the one it has while its name is its own.
  def suggested_label = name_changes? ? "#{name}#{suffix}" : old_label

  # What its DNS name adds to its name: -vm, as every instance's did once, or nothing.
  def suffix = old_label != instance.name && old_label.end_with?("-vm") ? "-vm" : ""

  # Whether the DNS name is one of its own choosing, which no longer follows the name.
  def dns_edited? = dns_label != suggested_label

  def zone = generated_values.to_h["dns_zone"]

  def old_dns = "#{old_label}.#{zone}"

  def new_dns = "#{dns_label}.#{zone}"

  def name_changes? = name != instance.name

  def dns_changes? = dns_label != old_label

  # Why it can't be renamed at all, or nil: the Name card's words in place of Rename.
  def blocked = blocked_by_instance || blocked_by_services || blocked_by_change || blocked_by_access

  # The tunnels with a route to it, in any tenant, as the last plans recorded main: [InstanceService].
  def tunnels
    @tunnels ||= InstanceService.where(state: "generated").where("services @> ?", { ServiceCatalog::TUNNEL => { routes: [ { vm: instance.name } ] } }.to_json).order(:tenant, :name).to_a
  end

  # The public hostnames that reach it through a tunnel.
  def hostnames = tunnels.flat_map { |row| row.services.dig(ServiceCatalog::TUNNEL, "routes").select { _1["vm"] == instance.name }.map { _1["hostname"] } }.uniq.sort

  # The tenants whose access rules name it, on main: { tenant => its file's state }.
  def rules = (@rules ||= ChangeRequest.tenant_access_states_on_main.select { |_, state| names_it?(state) }.sort.to_h)

  # Under the request lock, checked again there, like every other request.
  def submit!(actor:)
    return nil unless valid?

    RequestLock.hold(self) do
      ChangeRequest.propose!(root: instance.tenant, title: title.first(120), files:, actor:, kind: "rename", renamed_from: instance.name, rename_facts: facts,
                             audit: { "name" => [ instance.name, name ], "dns_name" => [ old_dns, new_dns ] })
    end
  end

  def title
    return "Change #{instance.name}'s DNS name to #{new_dns} in #{instance.tenant_label}" unless name_changes?

    "Rename #{instance.name} to #{name} in #{instance.tenant_label}"
  end

  def facts = { "dns" => [ old_dns, new_dns ], "tunnels" => tunnels.map { [ _1.tenant, _1.name ] }, "hostnames" => hostnames }

  # Every file it writes and deletes (RenameChange): the instance's first, whose path is the change's.
  def files = [ instance_file, *own_files, *tunnel_routes, *rule_files ]

  # Whether the change writes what this would now: not when a rule, a route or the instance's own file changed since.
  def same_as?(change)
    # Its deploy key's file is the worker's to take along, from main's own (Runs::ProposeJob#carry_key_file!).
    keys = [ change.root, change.renamed_from ].then { |of| [ Generated::InstanceKeyFile, Generated::OldKeysFile ].map { _1.path_for(*of) } }
    bare = ->(list) { list.reject { _1.key?("deploy_key") || _1.key?("old_keys") || keys.include?(_1["delete"]) }.map { |file| file.key?("services") ? { "services" => file["services"].except("content") } : file } }
    bare.(change.files) == bare.(files.as_json) && change.rename_facts.slice(*facts.keys) == facts
  end

  # An access file's state with the instance under its new name and DNS name: its place, its rules' targets, and rules from
  # it. Its aliases are keyed by the name, so they move (Generated::TenantAccessFile); a rule is keyed by its own id.
  def renamed_rules(state)
    tenant = Generated::TenantAccessFile.module_name(state["tenant"])
    state = state.deep_dup.except("moved")
    if (vm = state["vms"].delete(instance.name))
      state["vms"][name] = vm.merge("host" => new_dns)
      keys = [ [ "hosts", nil ], *vm["ports"].keys.sort.map { [ "ports", "/#{_1}" ] } ]
      state["moved"] = keys.map { |set, port| %w[from to].zip([ instance.name, name ]).to_h { |side, vm| [ side, %(module.#{tenant}.opnsense_firewall_alias.#{set}["#{vm}#{port}"]) ] } } if name_changes?
    end
    state["rules"].each do |rule|
      rule.merge!("source" => name, "source_host" => new_dns) if from_it?(rule)
      rule["targets"].each { _1["vm"] = name if _1["vm"] == instance.name }
    end
    state["openings"].to_a.each { _1["vm"] = name if _1["vm"] == instance.name }
    state
  end

  def conflict_message = "Another change for #{instance.name} or #{name} was opened just now: open it from Activity, or try again."

  private

  def service = (defined?(@service) ? @service : (@service = InstanceService.for(instance)))

  def services = service&.state == "generated" ? service.services : {}

  def names_it?(state) = state["vms"].key?(instance.name) || state["rules"].any? { from_it?(_1) }

  def from_it?(rule) = rule["from"] == "instance" && rule["source"] == instance.name

  def instance_file
    values = generated_values.merge("name" => name).except("dns_name")
    values["dns_name"] = dns_label unless dns_label == "#{name}-vm"
    { "write" => values, "moved_from" => (instance.name if name_changes?) }.compact
  end

  def own_files
    return [] unless name_changes?

    old, tenant = instance.name, instance.tenant
    found = [ { "delete" => instance.instance_file } ]
    found.push({ "services" => { "name" => name, "from" => old } }, { "delete" => Generated::ServicesFile.path_for(tenant, old) }) if service&.state == "generated"
    found.push({ "tunnel" => tunnel_values, "moved_from" => old }, { "delete" => Generated::TunnelFile.path_for(tenant, old) }) if services.key?(ServiceCatalog::TUNNEL)
    if (hosts = AccessControl.new(instance).main)
      found.push({ "access_control" => { "tenant" => tenant, "name" => name, "hostnames" => hosts }, "moved_from" => old }, { "delete" => Generated::AccessControlFile.path_for(tenant, old) })
    end
    found
  end

  # Its tunnel's file as main has it, under the new name. The tunnel's own name in Cloudflare stays: a new one would be
  # another tunnel.
  def tunnel_values = services_request.tunnel_on_main&.merge("name" => name, "routes" => ServicesRequest.route_hostnames(services[ServiceCatalog::TUNNEL]))

  def services_request = (@services_request ||= ServicesRequest.new(instance:))

  # The services files with a route to it, but its own, which name the instance and not its DNS name.
  def tunnel_routes
    return [] unless name_changes?

    tunnels.reject { _1.tenant == instance.tenant && _1.name == instance.name }.map { { "services" => { "name" => _1.name, "from" => _1.name, "tenant" => _1.tenant } } }
  end

  def rule_files
    return [] unless name_changes? || dns_changes?

    rules.map { |key, state| { "tenant_access" => { "tenant" => key, "state" => Generated::TenantAccessFile.new(tenant: key, state: renamed_rules(state)).state } } }
  end

  def blocked_by_instance
    name = instance.name
    return block("#{name} runs the console's worker, which its rename would cut off, and config/console.yml names it.", "Runs this console: can't be renamed", lasting: true) if MoveRequest.console_vm?(instance)
    return block_absent("#{name} isn't created yet: rename it once main is applied.", "renamed") unless instance.in_state && instance.in_git && instance.instance_file
    return block("Its file is hand-written: convert it to the generated form in a pull request whose plan shows no changes, then rename it here.", "Managed by hand: can't be renamed here", lasting: true) unless generated_values
    return block("Its disk label isn't known yet: refresh, then rename it.", "Refresh first: its disk isn't read yet") unless generated_values.key?("disk_label")

    block("#{name} is powered off: start it first, since its hostname is changed on the running server.", "Powered off: start it first") unless instance.running?
  end

  def blocked_by_services
    name = instance.name
    return block("Set up Instance access in Settings, Integrations first: the rename changes #{name}'s hostname.", "Set up [Instance access] first", :integrations) unless Integration.for("vm_access").set_up?
    return block("#{name}'s services file was edited by hand, so the console can't rename it: convert it first.", "Its [services] are managed by hand", :services) if service&.state == "edited"
    return block("#{name} has the GitHub runner, whose runners are registered under its name: remove GitHub runner first.", "Remove [GitHub runner] first", :runner) if services.key?(ServiceCatalog::RUNNER)
    return unless services.key?(ServiceCatalog::TUNNEL) && services_request.tunnel_on_main.nil?

    block("No merged change wrote #{name}'s tunnel file, so the console can't rename it.", "Its [Cloudflare Tunnel] is managed by hand", :tunnel)
  end

  def blocked_by_change
    waiting = blocked_by_tidy || blocked_by_hold(held_keys, except: @change&.id) || blocked_by_backup
    return waiting if waiting

    open = open_change and return block_open("Change ##{open.id} is open: finish it first.", open)
    busy = RebuildRequest.rebuild_refusal(instance) and block(busy, "After the rebuild") # a switch of maintenance is waited for (Runs::ApplyJob#take_turn!)
  end

  # Its tenant's root, the network's when a rule names it, and those of the tunnels that route to it.
  def held_keys = [ instance.tenant, *(Tenants::Roots::NETWORK if ruled?), *tunnels.map(&:tenant) ].uniq

  # A change open on it, its tenant's root, the network project when rules name it, or a services file that routes to it.
  def open_change
    ChangeRequest.open_on([ instance.tenant, *(Tenants::Roots::NETWORK if ruled?) ], except: @change&.id).first ||
      ChangeRequest.pending.where(target_path: tunnels.map(&:path)).where.not(id: @change&.id).order(:id).first ||
      ChangeRequest.putting_online(instance).where.not(id: @change&.id).first || kept_rules
  end

  # A failed change that keeps its rules, tried again after the rename, would write its file as it was before: one of a file
  # the rename writes, whether or not it still names the instance, or one that names it.
  def kept_rules
    ChangeRequest.unprepared_tenant_accesses.find { |change| change.tenant_access_entries.any? { |key, state| rules.key?(key) || (state && names_it?(state)) } }
  end

  # Whether a rule names it, on main or in an open change.
  def ruled? = ChangeRequest.tenant_access_states.any? { |_, states| states.any? { names_it?(_1) } }

  # An access file of its own (ACCESS-POLICIES), or a grant from it in another instance's: they join their tenants' files first.
  def blocked_by_access
    states = ChangeRequest.access_states
    own = states[instance.name].any? || ChangeRequest.pending_access(instance)
    return unless own || states.any? { |_, all| all.any? { |state| state["grants"].to_a.any? { from_it?(_1) } } }

    block("#{instance.name} is in an access file of the kind before tenants had their own: move its tenant's rules together first.", "Its [access rules] must join its tenant's first", [ :access, instance.tenant ])
  end

  def renamable
    reason = refusal and errors.add(:base, reason)
  end

  def name_fits
    return errors.add(:name, "Use 2 to 63 lowercase letters, digits and hyphens, starting with a letter and not ending with a hyphen") unless Generated::InstanceFile::NAME.match?(name)
    return errors.add(:name, "#{name} is reserved") if [ *Generated::InstanceFile::RESERVED, *HostnameUse::SPECIAL ].include?(name)

    taken = name_taken and errors.add(:name, taken)
  end

  # What has the name: an instance or an open change of any tenant, a retired one of its own tenant, whose row does, the
  # volumes kept from one, or another instance's backups.
  def name_taken
    case (holder = VmRequest.name_holder(name, except: @change&.id))
    when Instance then return "#{name} is already an instance in #{holder.tenant_label}"
    when ChangeRequest then return "#{name} is already used by change ##{holder.id} in #{Tenants::Roots.label(holder.root)}"
    end
    return "#{instance.tenant_label} had an instance named #{name}" if Instance.exists?(tenant: instance.tenant, name:)
    if (kept = Volume.unattached.where(volumes_file: name).order(:tenant).first)
      return "#{name}'s volumes are still kept in #{kept.tenant_label}"
    end

    # A retired one's of another tenant: the page a tunnel still shows for it would become this one's.
    if (tunnel = MaintenanceBoard.new.status(name).sides.find { _1.actual != :off })
      return "#{name} is still in maintenance on #{tunnel.name}: turn it off on its Cloudflare Tunnel first"
    end

    other = InstanceService.backing_up_to(name).where.not(tenant: instance.tenant, name: instance.name).first
    "#{other.name}'s backups are kept under #{name}" if other
  end

  def dns_label_fits
    return errors.add(:dns_label, "Use at most #{LABEL_MAX} characters") if dns_label.length > LABEL_MAX
    return errors.add(:dns_label, "Use lowercase letters, digits and hyphens, starting with a letter and not ending with a hyphen") unless Generated::InstanceFile::NAME.match?(dns_label)
    return errors.add(:dns_label, "#{dns_label} is reserved") if HostnameUse::SPECIAL.include?(dns_label)
    return errors.add(:dns_label, "#{new_dns} is a domain of its own. Choose another") if HostnameUse.domain?(new_dns)
    return errors.add(:dns_label, "#{new_dns} already exists") if Instance.current.where.not(id: instance.id).exists?(dns_name: new_dns) || InstanceService.routing(new_dns).exists?

    held = errors.none? && ChangeRequest.where.not(id: @change&.id).holding_dns(new_dns, except: instance) and return errors.add(:dns_label, held.dns_refusal(new_dns))
    use = HostnameUse.requested(new_dns) || HostnameUse.published(new_dns, except: @change&.id) and return errors.add(:dns_label, "#{use.words}. Choose another")

    used = integration_refusal and errors.add(:dns_label, used)
  end

  # An address in Settings, Integrations with the old DNS name would stop working: Fleet Security's own is what every agent
  # reports to.
  def integration_refusal
    found = Integration.where.not(settings: nil).order(:provider).find { |row| row.settings.values.any? { address_host(_1) == old_dns } } or return
    found.provider == "fleet_cmdb" ? "Fleet agents report to #{old_dns}, so keep it as the DNS name" : "#{found.label} in Settings uses #{old_dns}, so keep it as the DNS name"
  end

  # The host an address names, with or without a scheme and a port.
  def address_host(value) = value.to_s.downcase[%r{\A(?:https?://)?([a-z0-9.-]+?)\.?(?::\d+)?(?:/.*)?\z}, 1]

  def something_changes
    errors.add(:base, "That is its name already.") unless name_changes? || dns_changes?
  end

  def reset_checks
    %i[@generated_values @service @services_request @tunnels @rules].each { remove_instance_variable(_1) if instance_variable_defined?(_1) }
  end
end
