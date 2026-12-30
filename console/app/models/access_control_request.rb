# A change of an instance's Cloudflare Access (CLOUDFLARE-ACCESS-SERVICE, FR-6.9, ADR 0025; mockups
# services-v3-cf-access*.html): Install, Protect a hostname, Edit policy, Add and Remove a bypass path, Remove protection
# and Remove. Each writes the instance's generated access_control_<vm>.tf (or deletes it), with its tenant root's
# variables.tf when it is the first Cloudflare Access there or the last, through the usual change: a pull request, a
# plan of the root with the lists passed in, approval with a second factor, and an apply from main. The checks here
# are the catalog check's (ADR 0025): the worker checks the plan again, and Cloudflare's own applications.
#
# Install also saves the first allow list, in the console only, when there is none yet: nothing in Cloudflare changes
# until a hostname is protected. Lists are shared by every instance, so with one already the dialog asks for none.
class AccessControlRequest
  include ActiveModel::Model

  # put_online: both in one, a part of the change that puts the app online (OnlineRequest), which says what it writes (files).
  OPERATIONS = %w[install protect edit add_bypass remove_bypass unprotect remove put_online].freeze

  attr_reader :instance, :operation, :hostname, :allow, :session, :path, :list_name, :email

  validate :changeable

  def initialize(instance:, operation:, hostname: nil, allow: nil, session: nil, path: nil, list_name: nil, email: nil)
    @instance = instance
    @operation = operation.to_s
    @hostname = hostname.to_s.strip.downcase.chomp(".").presence
    @allow = allow.to_s.strip.presence
    @session = session.to_s.strip.presence
    @path = path.to_s.strip.presence
    @list_name = list_name.to_s.strip.downcase.presence
    @email = AccessAllowList.normalize(email).presence
  end

  def control = @control ||= AccessControl.new(instance)

  # What the Cloudflare integration's last check found (Integrations::Cloudflare.access), or nil.
  def check = defined?(@check) ? @check : (@check = Integrations::Cloudflare.access)

  # Install asks for the first allow list only while the console has none.
  def first_list? = !AccessAllowList.exists?

  # Whether put_online makes the list that it uses: with none yet, or as asked for.
  def makes_list? = operation == "put_online" && list_name.present?

  # The list it makes, with its one address, in the caller's transaction.
  def make_list!(actor)
    list = AccessAllowList.create!(name: list_name)
    list.save_addresses!([ email ], actor:)
  end

  # The change, or nil with errors saying why none was opened. Install's first list and the change are made in the one
  # transaction RequestLock.hold opens: both or neither.
  def submit!(actor:)
    RequestLock.hold(self) do
      make_list!(actor) if operation == "install" && first_list?
      parts = { root: instance.tenant, kind: "access_control", title: title.first(120), files:, actor:, audit: { "access_control" => operation, "hostname" => hostname, "path" => path }.compact }
      stopped = stopped_change&.lock!
      if stopped && !stopped.access_to_take_over?
        errors.add(:base, "Change ##{stopped.id} is running again.")
        raise ActiveRecord::Rollback
      end
      stopped&.update!(state: "superseded") # one open change for each file
      ChangeRequest.propose!(**parts).tap { stopped&.superseded!(by: _1, actor:) }
    end
  end

  # The change on main that stopped, whose place this one takes, or nil: this one's plan has all that main has, so it brings what that one
  # didn't, or takes it away. If this one ends unmerged, that one is open again (ChangeRequest#reopen_taken_back!).
  def stopped_change = (control.pending_change unless control.blocking_change || operation == "put_online")

  # Why the operation can't open a change now, or nil: what the dialogs say before anything is typed.
  def refusal
    return control.refusal if control.refusal
    if (open = control.pending_change) && open != stopped_change
      return "Change ##{open.id} on #{instance.name}'s Cloudflare Access is open: #{open.merged? ? 'finish it' : 'approve or reject it'} first."
    end
    renaming = ChangeRequest.pending_for(instance)
    return "Change ##{renaming.id} renames #{instance.name}: finish it first." if renaming&.kind == "rename"
    return "Cloudflare Access is already on #{instance.name}." if operation == "install" && control.installed?
    return "Cloudflare Access isn't on #{instance.name}." if %w[install put_online].exclude?(operation) && !control.installed?

    case operation
    when "install" then install_refusal
    when "protect" then token_refusal
    when "put_online" then control.installed? ? token_refusal : install_refusal
    when "remove" then "Remove protection from every hostname first." if control.hosts.any?
    end
  end

  # Why the token or the account can't be used now (ADR 0025 point 3, 4): naming the permission the token lacks.
  def token_refusal
    return "Test the Cloudflare integration in Settings, Integrations first: its last test didn't reach Cloudflare Access." unless check
    return "The Cloudflare integration's token lacks #{check.missing.to_sentence}. Add #{check.missing.one? ? 'that permission' : 'them'} to the token in Cloudflare, then test it again." if check.missing.any?
    return "Cloudflare Access couldn't be listed at the last test: test Cloudflare again in Settings, Integrations." if check.unlisted

    "The Cloudflare account has no One-time PIN login method. Add One-time PIN under #{Integrations::CloudflareAccess::LOGIN_METHODS}, then try again." unless check.one_time_pin
  end

  # The instance's hostnames after the operation, as its file will have them.
  def hostnames
    hosts = control.hosts.map(&:to_file)
    case operation
    when "protect", "put_online" then hosts + [ { "hostname" => hostname, "allow" => makes_list? ? list_name : allow, "session" => session, "bypass" => [] } ]
    when "edit" then hosts.map { _1["hostname"] == hostname ? _1.merge("allow" => allow, "session" => session) : _1 }
    when "add_bypass" then hosts.map { _1["hostname"] == hostname ? _1.merge("bypass" => _1["bypass"] + [ path ]) : _1 }
    when "remove_bypass" then hosts.map { _1["hostname"] == hostname ? _1.merge("bypass" => _1["bypass"] - [ path ]) : _1 }
    when "unprotect" then hosts.reject { _1["hostname"] == hostname }
    else hosts
    end
  end

  # Main has the policy as it is, and Cloudflare hasn't: the change has nothing to merge, and sets it up (ChangeRequest#of_main?).
  def sets_up? = operation == "edit" && control.host(hostname.to_s)&.to_file&.slice("allow", "session") == { "allow" => allow, "session" => session } && !control.in_place?(hostname)

  def title
    return "Set up #{hostname}'s sign-in" if sets_up?

    name = instance.name
    { "install" => "Install Cloudflare Access on #{name}", "protect" => "Protect #{hostname} on #{name}", "edit" => "Edit #{hostname}'s Access policy",
      "add_bypass" => "Bypass #{path} on #{hostname}", "remove_bypass" => "Remove bypass path #{path} from #{hostname}",
      "unprotect" => "Remove protection from #{hostname}", "put_online" => "Put #{hostname} online", "remove" => "Remove Cloudflare Access from #{name}" }.fetch(operation)
  end

  def conflict_message = "Another change of #{instance.name}'s Cloudflare Access was opened just now: open it from Activity, or try again."

  # What it writes: its file, and the root's variables.tf with the first there or without the last.
  def files
    tenant = instance.tenant
    file = operation == "remove" ? { "delete" => control.path } : { "access_control" => { "tenant" => tenant, "name" => instance.name, "hostnames" => hostnames, "main" => (true if sets_up?) }.compact }
    variables = case operation
    when "install", "put_online" then { "access" => true } if !control.installed? && control.others_in_root.empty?
    when "remove" then { "access" => false } if control.others_in_root.empty?
    end
    root_file = { "tenant_root" => { "tenant" => tenant, "file" => "variables.tf", "bucket" => bucket }.merge(variables) } if variables
    [ file, root_file ].compact
  end

  private

  def reset_checks
    @control = nil
    remove_instance_variable(:@check) if defined?(@check)
  end

  def bucket = AccessControl.bucket

  def install_refusal
    reason = token_refusal
    return reason if reason
    return "Set up the State bucket in Settings, Integrations first." if bucket.blank?

    # An open retire may take the variables out of the root, as an open install or removal may write them.
    open = ChangeRequest.pending.where(kind: AccessControl::WRITES + %w[retire]).find { |change| change.files.any? { _1.dig("tenant_root", "tenant") == instance.tenant } }
    "Change ##{open.id} writes #{instance.tenant_label}'s variables.tf for Cloudflare Access: approve or reject it first." if open
  end

  def changeable
    return errors.add(:base, "Unknown operation.") unless OPERATIONS.include?(operation)

    reason = refusal
    return errors.add(:base, reason) if reason

    send(:"check_#{operation}")
  end

  def check_install
    check_new_list if first_list?
  end

  def check_new_list
    errors.add(:base, "There is an allow list #{list_name} already: choose it, or give the new one another name.") if AccessAllowList.exists?(name: list_name)
    errors.add(:base, "Name the #{first_list? ? 'first' : 'new'} allow list: lowercase letters, digits and dashes, starting with a letter.") unless AccessAllowList::NAME.match?(list_name.to_s)
    errors.add(:base, "Give the #{first_list? ? 'first' : 'new'} allow list an email address.") unless email && AccessAllowList.valid_address?(email)
  end

  def check_protect
    return errors.add(:base, "Type a hostname, such as app.example.com.") unless Generated::AccessControlFile::HOST.match?(hostname.to_s)

    outside = zone_refusal and return errors.add(:base, outside)

    claimed = AccessControl.claims[hostname]
    if claimed.include?(control.path)
      errors.add(:base, "#{hostname} is protected on #{instance.name} already.")
    elsif claimed.any?
      errors.add(:base, "#{hostname} is protected on #{AccessControl.owner(claimed.first).last} already.")
    elsif (made = check.app_domains.find { Integrations::CloudflareAccess.covers?(hostname, _1) })
      errors.add(:base, "Cloudflare already has an Access application for #{made == hostname ? 'this hostname' : made}, made outside op-works. Remove it in Cloudflare first, then try again.")
    end
    check_policy
  end

  def check_put_online = check_protect

  # Cloudflare takes an application only for a hostname in the account's own zones, and says so only when it is applied.
  def zone_refusal
    zones = Integrations::Cloudflare.zones
    return "Whether #{hostname} is in one of your zones can't be told. #{Integrations::Cloudflare.refusal}" if zones.nil?

    "#{hostname} isn't in a zone the Cloudflare token can edit: #{zones.map(&:name).to_sentence}." if zones.none? { hostname == _1.name || hostname.end_with?(".#{_1.name}") }
  end

  def check_edit
    current = known_host or return
    check_policy
    errors.add(:base, "Nothing changes: pick another list or session.") if errors.none? && current.allow == allow && current.session == session && !sets_up?
  end

  def check_policy
    if makes_list? then check_new_list
    elsif !AccessAllowList.find_by(name: allow.to_s)&.members&.exists? then errors.add(:base, "Pick an allow list with an address: an empty list lets no one in.")
    end
    errors.add(:base, "Pick a session: #{AccessControl::SESSIONS.values.to_sentence(last_word_connector: ' or ')}.") unless AccessControl::SESSIONS.key?(session.to_s)
  end

  def check_add_bypass
    current = known_host or return
    reason = Generated::AccessControlFile.bypass_refusal(path.to_s)
    return errors.add(:base, reason) if reason

    return errors.add(:base, "#{hostname} has the bypass path #{path} already.") if current.bypass.include?(path)

    # A bypass path is an application of its own: one Cloudflare already has, made outside op-works, is refused too.
    errors.add(:base, "Cloudflare already has an Access application for #{hostname}#{path}, made outside op-works. Remove it in Cloudflare first, then try again.") if check&.app_domains&.include?("#{hostname}#{path}")
  end

  def check_remove_bypass
    current = known_host or return
    errors.add(:base, "#{hostname} has no bypass path #{path}.") unless current.bypass.include?(path)
  end

  def check_unprotect = known_host

  def check_remove = nil

  def known_host
    control.host(hostname.to_s) || (errors.add(:base, "#{hostname || 'That hostname'} isn't protected on #{instance.name}.") && nil)
  end
end
