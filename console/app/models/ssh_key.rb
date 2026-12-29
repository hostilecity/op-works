# A public key that may sign in to instances (SSH-KEYS; docs/backlog/specs/ssh-keys.md). Never a private one.
#
# personal: one main lists in admin_ssh_public_keys but the console's own, as the worker last read it (Runs::SshKeysSync),
# by its comment. On every new and rebuilt instance.
#
# deploy: a tenant's one deploy key, on the tenant's new and rebuilt instances. Its pair is made in the browser, and only
# this half is sent. made_by_label and made_at: who made it and when; none when main has a key nobody made here. main_at:
# since when main has its file (Generated::DeployKeyFile), which the next change that makes an instance writes until then.
# everywhere_at: since when it is approved for the instances that were there (Runs::SshKeysJob). used_at: when it was first on an instance. Until then it isn't trusted for being here: saving it takes no code, so Review
# and each approval say who made it and when, and it can be replaced.
class SshKey < ApplicationRecord
  # Said to whoever pasted or made it. Never has what was typed.
  class Refused < StandardError; end

  PRIVATE = /PRIVATE KEY|PuTTY-User-Key-File/ # the last is PuTTY's own form
  NOT_A_KEY = "That isn't a public key. Paste the whole line, such as ssh-ed25519 AAAA…".freeze
  ITS_PRIVATE_HALF = "That's a private key. It wasn't kept. Paste the one that ends in .pub".freeze

  # The console's own lines on the instances and the page.
  RESERVED = [ Runs::ConsoleKey::COMMENT, "console" ].freeze

  validates :kind, inclusion: { in: %w[personal deploy] }
  validates :fingerprint, format: { with: %r{\ASHA256:[A-Za-z0-9+/]{43}\z} }
  validates :public_key, format: { with: %r{\A[a-z0-9-]+ [A-Za-z0-9+/]+=*\z} }

  scope :personal, -> { where(kind: "personal").order(:name, :id) }
  scope :deploy, -> { where(kind: "deploy") }

  class << self
    def deploy_of(tenant) = deploy.find_by(tenant:)

    # The keys approved for the instances of a tenant that were there: its deploy key, and those on every instance.
    def approved_for(tenant) = where.not(everywhere_at: nil).and(where(kind: "deploy", tenant:).or(where(kind: "personal"))).order(:kind, :id).to_a

    # Asks to add a key to every instance: its change, which waits for an approval, or Refused.
    def add!(name:, public_key:, actor:)
      raise Refused, "No key can be added yet" unless addable?

      key = read(public_key)
      named = name.to_s.strip
      raise Refused, "Give it a name of letters, digits, spaces and . _ @ -" unless Generated::PersonalKeysFile::NAME.match?(named)

      raise Refused, "That name is the console's own. Give it another" if RESERVED.include?(named.downcase)

      transaction do
        RequestLock.take
        refuse_twice!(Integrations::InstanceAccess.fingerprint(key), everywhere: true)
        raise Refused, "That was the console's own key. Use another" if console_was?(Integrations::InstanceAccess.fingerprint(key))
        raise Refused, "#{named} is another key's name. Give it one of its own" if personal.exists?([ "lower(name) = ?", named.downcase ])
        raise Refused, "Change ##{adding_change.id} adds a key already. Finish or reject it first" if adding_change
        raise Refused, "There is no tenant yet" if (roots = Tenants::Roots.vm).empty?

        # The worker writes main's own list with it (Runs::ProposeJob#list_personal_key!).
        ChangeRequest.propose!(root: Tenants::Roots::NETWORK, kind: "ssh_key", title: "Add SSH key #{named}", files: [ { "personal_keys" => { "add" => { "name" => named, "public_key" => key }, "roots" => roots, "lines" => [ "#{key} #{named}" ] } } ], actor:)
      end
    rescue ChangeRequest::Held => e
      raise Refused, e.message
    end

    # The open change that adds one, or nil.
    def adding_change = ChangeRequest.pending.where(kind: "ssh_key").order(:id).first

    # Whether main's list was taken here once (Runs::SshKeysSync), so that whatever comes on it later was added here or is a stranger's.
    # In the audit log, since no key's own row lasts: they go when main no longer lists them.
    def taken? = AuditEvent.exists?(action: Audit::Actions::SSH_KEYS_TAKEN)

    def taken!(fingerprints) = Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::SSH_KEYS_TAKEN, target_label: "SSH keys", changes: { "fingerprints" => fingerprints })

    # Whether one can be added: main has the list in one file, as Runs::SshKeysSync saw. While shared.tfvars has it too, no change adds to it.
    def addable? = AuditEvent.exists?(action: Audit::Actions::SSH_KEYS_ADDABLE)

    def addable! = addable? || Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::SSH_KEYS_ADDABLE, target_label: "SSH keys")

    # Whether a key is, or once was, the one the console signs in with: main listed it then, an instance was made with it, or a change was approved with it.
    def console_was?(fingerprint)
      AuditEvent.where(action: Audit::Actions::SSH_KEYS_CONSOLE).exists?([ "changeset ->> 'fingerprint' = ?", fingerprint ]) ||
        Instance.exists?(console_key: fingerprint) || ChangeRequest.exists?(console_key: fingerprint)
    end

    def console_seen!(fingerprint)
      return if AuditEvent.where(action: Audit::Actions::SSH_KEYS_CONSOLE).exists?([ "changeset ->> 'fingerprint' = ?", fingerprint ])

      Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::SSH_KEYS_CONSOLE, target_label: "SSH keys", changes: { "fingerprint" => fingerprint })
    end

    # Main's lines without the console's earlier keys: it was replaced, so it goes on no instance again. own: the one it has now.
    def without_earlier(lines, own: Integrations::InstanceAccess.current)
      lines.reject do |line|
        next unless line.split(" ")[1]

        found = Integrations::InstanceAccess.fingerprint(line)
        found != own && console_was?(found)
      end
    end

    # The change that put a key on main, or nil: it was approved, so its key is nobody else's. An applied one counts for a day, in which a
    # plan of main from before it may still have dropped the key's row: a key put back on main long after it was taken off isn't known.
    def merged_with(public_key) = ChangeRequest.where(kind: "ssh_key").where.not(merge_sha: nil).where("state <> 'applied' OR merged_at > ?", 1.day.ago).where("files @> ?", [ { "personal_keys" => { "add" => { "public_key" => public_key } } } ].to_json).order(:id).last

    # The first of these lines, as main lists them, whose key nobody added here, or nil. A new console's are taken as they are.
    def unknown(lines)
      known = personal.where(stranger: false).pluck(:public_key)
      return if known.empty? && !taken?

      own = Integrations::InstanceAccess.current
      without_earlier(lines, own:).find do |line|
        key = line.split(" ").first(2).join(" ")
        known.exclude?(key) && Integrations::InstanceAccess.fingerprint(key) != own && merged_with(key).nil?
      end
    end

    # The key an applied change added, approved for every instance.
    def added_by(change)
      key = change.files.first["personal_keys"]["add"]
      personal.find_or_initialize_by(fingerprint: Integrations::InstanceAccess.fingerprint(key["public_key"])).tap do |row|
        row.update!(kind: "personal", name: key["name"], public_key: key["public_key"], made_by_label: change.requested_by_label, made_at: change.created_at, main_at: Time.current, everywhere_at: Time.current, stranger: false)
      end
    end

    # "type body" of what was typed, or Refused. Its comment goes, and a line with options isn't taken.
    def read(typed)
      text = typed.to_s.strip
      raise Refused, ITS_PRIVATE_HALF if text.match?(PRIVATE)

      type, body = text.split(/[ \t]+/, 3)
      raise Refused, NOT_A_KEY unless text.lines.one? && type.match?(/\A(?:ssh|ecdsa|sk-ssh|sk-ecdsa)-[a-z0-9@.-]{1,60}\z/)
      raise Refused, NOT_A_KEY if Integrations::Checks::VmAccess::TYPES.key?(type) && Integrations::Checks::VmAccess.fields_of(type, body).nil?

      refusal = Integrations::Checks::VmAccess.refusal("#{type} #{body}")
      raise Refused, refusal.upcase_first if refusal
      raise Refused, "That key is too long: use Ed25519" if body.length > 2_000

      "#{type} #{body}"
    end

    # Saves tenant's deploy key, made in the browser or pasted. fingerprint: what the browser worked out from the pair it
    # holds, nil for a pasted one. replaces: the fingerprint of the one the page showed, nil for none. Under the lock that a
    # request takes, so no change is made with one key while another takes its place.
    def make!(tenant:, public_key:, actor:, fingerprint: nil, replaces: nil)
      key = read(public_key)
      found = Integrations::InstanceAccess.fingerprint(key)
      raise Refused, "The key didn't arrive as it was made. Try again" unless fingerprint.nil? || fingerprint == found

      transaction do
        RequestLock.take
        row = deploy_of(tenant.key)
        next row if row&.fingerprint == found # sent twice

        refuse_taken!(tenant, row, replaces)
        refuse_twice!(found)
        was = row&.fingerprint
        row ||= new(kind: "deploy", tenant: tenant.key)
        row.update!(name: tenant.name, public_key: key, fingerprint: found, made_by_label: actor.email, made_at: Time.current, main_at: nil, used_at: nil, everywhere_at: nil)
        tenant.update!(deploy_key_not_needed: false)
        Audit.record(actor:, action: was ? Audit::Actions::DEPLOY_KEY_REPLACED : Audit::Actions::DEPLOY_KEY_MADE, target: tenant, changes: { "fingerprint" => [ was, found ] })
        row
      end
    end

    # No app is deployed to the tenant's instances, so its requests don't ask for a key. One can still be made.
    def not_needed!(tenant:, actor:)
      transaction do
        RequestLock.take
        next false if deploy_of(tenant.key) || tenant.reload.deploy_key_not_needed

        tenant.update!(deploy_key_not_needed: true)
        Audit.record(actor:, action: Audit::Actions::DEPLOY_KEY_NOT_NEEDED, target: tenant, changes: {})
        true
      end
    end

    # The keys an instance was made with are on an instance from now on.
    def used!(keys, now: Time.current)
      where(kind: "deploy", used_at: nil, fingerprint: Array(keys).map { _1["fingerprint"] }).update_all(used_at: now, updated_at: now)
    end

    # A read found these on an instance: main's own among them were used, one that nobody approved wasn't.
    def found!(keys) = deploy.where.not(main_at: nil).used!(keys)

    # An applied change's key is on main, before the next plan reads it there (Runs::SshKeysSync).
    def on_main!(change)
      keys = change.files.filter_map { _1.is_a?(Hash) && _1.dig("deploy_key", "public_key") }
      deploy.where(tenant: change.root, public_key: keys, main_at: nil).update_all(main_at: Time.current) if keys.any?
    end

    # What a change that makes or rebuilds an instance in tenant writes: the key's file, while main hasn't got it.
    def files_for(tenant)
      row = deploy_of(tenant)
      row && row.main_at.nil? ? [ { "deploy_key" => { "tenant" => tenant, "public_key" => row.public_key } } ] : []
    end

    private

    def refuse_taken!(tenant, row, replaces)
      return if row.nil? && replaces.nil?
      raise Refused, "#{tenant.name}'s deploy key is another by now. Reload the page" unless row && row.fingerprint == replaces
      raise Refused, "#{tenant.name}'s deploy key is on an instance, so it can't be replaced here yet" if row.used_at

      raise Refused, "#{tenant.name}'s deploy key is being added to instances now. Wait until that has ended" if row.adding
      open = row.carried_by and raise Refused, "Change ##{open.id} has this key. Finish or reject it first"
    end

    def refuse_twice!(found, everywhere: false)
      other = find_by(fingerprint: found)
      raise Refused, "That key is #{other.tenant ? "#{other.tenant}'s deploy key" : other.name} already#{". Each app needs one of its own" if other.tenant || !everywhere}" if other
      raise Refused, "That is the console's own key" if found == Integrations::InstanceAccess.current
    end
  end

  # The open change that puts it on main, or nil.
  def carried_by = ChangeRequest.pending.where(root: tenant).where("files @> ?", [ { "deploy_key" => { "public_key" => public_key } } ].to_json).order(:id).first

  # The run that is putting it on the tenant's instances, or is about to.
  def adding = Run.where(job_type: "ssh_keys", root: tenant, state: %w[queued running]).last

  # The instances it belongs on that aren't known to have it: its tenant's, or everyone's.
  def missing = spread(Instance.current.where({ tenant: }.compact).where(in_git: true, in_state: true).order(:name).to_a).last

  # A key that main lists and nobody added here is one of the owner's after all: he gave a code for it. It goes on the instances that
  # are there too, as one added here does.
  def known!(actor:)
    transaction do
      update!(stranger: false, made_by_label: actor.email, made_at: Time.current, everywhere_at: Time.current)
      Audit.record(actor:, action: Audit::Actions::SSH_KEY_KNOWN, target_label: "SSH key #{name}", changes: { "fingerprint" => fingerprint })
    end
  end

  # The change that put it on the instances that were there, or that tried to, or nil: approved with a code by itself.
  def put_by = ChangeRequest.where(root: tenant, state: "applied").where("plan_summary ->> 'puts_key' = ?", fingerprint).order(:id).last

  # Approved, with a code, for the instances that are there: those the page named, or Refused. It starts the run.
  def everywhere!(actor:, seen:)
    transaction do
      RequestLock.take
      lock!
      raise Refused, "main hasn't got #{tenant}'s deploy key yet" unless main_at
      raise Refused, "The key or the instances are others by now. Check them again" unless seen == seen_as

      update!(everywhere_at: Time.current)
      Audit.record(actor:, action: Audit::Actions::DEPLOY_KEY_PUT, target: Tenant.find_by!(key: tenant), changes: { "fingerprint" => fingerprint, "instances" => missing.map(&:name) })
      Runs.put_keys!(tenant:, actor:)
    end
  end

  # What a page showed of it: the key, and the instances without it.
  def seen_as = Digest::SHA256.hexdigest([ fingerprint, *missing.map(&:name) ].to_json)

  # The change that puts it on main and then on the tenant's instances, for one that main hasn't got.
  def propose!(actor:)
    transaction do
      RequestLock.take
      reload
      raise Refused, "main has #{tenant}'s deploy key already. Reload the page" if main_at
      raise Refused, "Change ##{carried_by.id} has this key. Finish or reject it first" if carried_by
      raise Refused, "#{tenant} has no instances to add it to" if missing.empty?

      ChangeRequest.propose!(root: tenant, kind: "deploy_key", title: "Add #{tenant}'s deploy key", files: self.class.files_for(tenant), actor:)
    end
  rescue ChangeRequest::Held => e
    raise Refused, e.message
  end

  # Whether it is one the console had before the key it has now. Main lists it still.
  def earlier_console? = fingerprint != Integrations::InstanceAccess.current && self.class.console_was?(fingerprint)

  # What a run calls it.
  def said = tenant ? "#{tenant}'s deploy key" : name

  # Its private half's file, as the browser names it.
  def file_name = "#{tenant}-deploy-key"

  # The tenant's instances known to have it, and the others.
  def spread(instances) = instances.partition { _1.opened_by?(fingerprint) }
end
