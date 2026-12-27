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

  OPERATIONS = %w[install protect edit add_bypass remove_bypass unprotect remove].freeze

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

  # The change, or nil with errors saying why none was opened. Install's first list and the change are made in the one
  # transaction RequestLock.hold opens: both or neither.
  def submit!(actor:)
    RequestLock.hold(self) do
      if operation == "install" && first_list?
        list = AccessAllowList.create!(name: list_name)
        list.save_addresses!([ email ], actor:)
      end
      ChangeRequest.propose!(root: instance.tenant, kind: "access_control", title: title.first(120), files:, actor:,
                             audit: { "access_control" => operation, "hostname" => hostname, "path" => path }.compact)
    end
  end

  # Why the operation can't open a change now, or nil: what the dialogs say before anything is typed.
  def refusal
    return control.refusal if control.refusal
    if (open = control.pending_change)
      return "Change ##{open.id} on #{instance.name}'s Cloudflare Access is open: approve or reject it first."
    end
    renaming = ChangeRequest.pending_for(instance)
    return "Change ##{renaming.id} renames #{instance.name}: finish it first." if renaming&.kind == "rename"
    return "Cloudflare Access is already on #{instance.name}." if operation == "install" && control.installed?
    return "Cloudflare Access isn't on #{instance.name}." if operation != "install" && !control.installed?

    case operation
    when "install" then install_refusal
    when "protect" then token_refusal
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
    when "protect" then hosts + [ { "hostname" => hostname, "allow" => allow, "session" => session, "bypass" => [] } ]
    when "edit" then hosts.map { _1["hostname"] == hostname ? _1.merge("allow" => allow, "session" => session) : _1 }
    when "add_bypass" then hosts.map { _1["hostname"] == hostname ? _1.merge("bypass" => _1["bypass"] + [ path ]) : _1 }
    when "remove_bypass" then hosts.map { _1["hostname"] == hostname ? _1.merge("bypass" => _1["bypass"] - [ path ]) : _1 }
    when "unprotect" then hosts.reject { _1["hostname"] == hostname }
    else hosts
    end
  end

  def title
    name = instance.name
    { "install" => "Install Cloudflare Access on #{name}", "protect" => "Protect #{hostname} on #{name}", "edit" => "Edit #{hostname}'s Access policy",
      "add_bypass" => "Bypass #{path} on #{hostname}", "remove_bypass" => "Remove bypass path #{path} from #{hostname}",
      "unprotect" => "Remove protection from #{hostname}", "remove" => "Remove Cloudflare Access from #{name}" }.fetch(operation)
  end

  def conflict_message = "Another change of #{instance.name}'s Cloudflare Access was opened just now: open it from Activity, or try again."

  private

  def reset_checks
    @control = nil
    remove_instance_variable(:@check) if defined?(@check)
  end

  def files
    tenant = instance.tenant
    file = operation == "remove" ? { "delete" => control.path } : { "access_control" => { "tenant" => tenant, "name" => instance.name, "hostnames" => hostnames } }
    variables = case operation
    when "install" then { "access" => true } if control.others_in_root.empty?
    when "remove" then { "access" => false } if control.others_in_root.empty?
    end
    root_file = { "tenant_root" => { "tenant" => tenant, "file" => "variables.tf", "bucket" => bucket }.merge(variables) } if variables
    [ file, root_file ].compact
  end

  def bucket = AccessControl.bucket

  def install_refusal
    reason = token_refusal
    return reason if reason
    return "Set up the State bucket in Settings, Integrations first." if bucket.blank?

    # An open retire may take the variables out of the root, as an open install or removal may write them.
    open = ChangeRequest.pending.where(kind: %w[access_control retire]).find { |change| change.files.any? { _1.dig("tenant_root", "tenant") == instance.tenant } }
    "Change ##{open.id} writes #{instance.tenant_label}'s variables.tf for Cloudflare Access: approve or reject it first." if open
  end

  def changeable
    return errors.add(:base, "Unknown operation.") unless OPERATIONS.include?(operation)

    reason = refusal
    return errors.add(:base, reason) if reason

    send(:"check_#{operation}")
  end

  def check_install
    return unless first_list?

    errors.add(:base, "Name the first allow list: lowercase letters, digits and dashes, starting with a letter.") unless AccessAllowList::NAME.match?(list_name.to_s)
    errors.add(:base, "Give the first allow list an email address.") unless email && AccessAllowList.valid_address?(email)
  end

  def check_protect
    return errors.add(:base, "Type a hostname, such as app.example.com.") unless Generated::AccessControlFile::HOST.match?(hostname.to_s)

    claimed = AccessControl.claims[hostname]
    if claimed.include?(control.path)
      errors.add(:base, "#{hostname} is protected on #{instance.name} already.")
    elsif claimed.any?
      errors.add(:base, "#{hostname} is protected on #{AccessControl.owner(claimed.first).last} already.")
    elsif check.app_domains.include?(hostname)
      errors.add(:base, "Cloudflare already has an Access application for this hostname, made outside op-works. Remove it in Cloudflare first, then try again.")
    end
    check_policy
  end

  def check_edit
    current = known_host or return
    check_policy
    errors.add(:base, "Nothing changes: pick another list or session.") if errors.none? && current.allow == allow && current.session == session
  end

  def check_policy
    errors.add(:base, "Pick an allow list with an address: an empty list lets no one in.") unless AccessAllowList.find_by(name: allow.to_s)&.members&.exists?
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
