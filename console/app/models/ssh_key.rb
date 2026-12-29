# A public key that may sign in to instances (SSH-KEYS; docs/backlog/specs/ssh-keys.md). Never a private one.
#
# personal: one main lists in admin_ssh_public_keys but the console's own, as the worker last read it (Runs::SshKeysSync),
# by its comment. On every new and rebuilt instance. Rotate puts another in its place, by its name: one change
# takes the old one off main and off every instance as the new one goes on (the owner, 2026-12-29: "Swap at once").
#
# deploy: what was a tenant's one deploy key, before a key was one instance's (InstanceKey). None is made any more. The rows stay for a
# rollback, and for the instances that have such a key (InstanceKey.carry_over!) or were promised it by a change that waited.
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
  # Without those that are being removed (removing: { "change", "by", "at" }): no instance is made with one from then on.
  scope :staying, -> { personal.where(removing: nil) }
  # Those that instances get. off_since: since when a removal that didn't go through left a key off some of them, or all. It goes on none
  # until it is put back with a code.
  scope :given, -> { staying.where(off_since: nil) }
  # Those that come off the instances: once the worker found the key on main's list (leave!).
  scope :leaving, -> { personal.where("removing ->> 'started' = 'true'") }

  class << self
    # The keys on every instance that are approved for those that are there too.
    def everywhere = given.where.not(everywhere_at: nil).to_a

    # The tenant's instances that aren't known to have a key approved for them, their own deploy key or one that is on every instance, or
    # that may still have one that was taken off all.
    def owed(tenant) = (InstanceKey.owed(tenant) | everywhere.flat_map(&:missing).select { _1.tenant == tenant } | losing(tenant) | ConsoleKeyRotation.current&.owed(tenant).to_a).sort_by(&:name) - ConsoleKeyRotation.left_out

    # Those that are known to have a key that goes from every instance, or whose keys were never read.
    def losing(tenant)
      going = RemovedSshKey.going
      return [] if going.empty?

      ConsoleKeyRotation.in_turn(Instance.current.where(tenant:, in_git: true, in_state: true).order(:name).select { |instance| instance.ssh_keys.nil? || going.any? { instance.opened_by?(_1) && instance.approved_key != _1 } })
    end

    # Asks to add a key to every instance: its change, which waits for an approval, or Refused. rotates: the key whose place it takes, and
    # whose name it has.
    def add!(public_key:, actor:, name: nil, rotates: nil)
      raise Refused, "No key can be added yet" unless addable?

      key = read(public_key)
      named = rotates ? rotates.name : name.to_s.strip
      raise Refused, "Give it a name of letters, digits, spaces and . _ @ -" unless Generated::PersonalKeysFile::NAME.match?(named)

      raise Refused, "That name is the console's own. Give it another" if RESERVED.include?(named.downcase)

      transaction do
        RequestLock.take
        refuse_twice!(Integrations::InstanceAccess.fingerprint(key))
        raise Refused, "That is the console's own key" if ConsoleKeyRotation.fingerprints.include?(Integrations::InstanceAccess.fingerprint(key))
        raise Refused, "That was the console's own key. Use another" if earlier_console?(Integrations::InstanceAccess.fingerprint(key))
        raise Refused, "#{named} is another key's name. Give it one of its own" if rotates.nil? && personal.exists?([ "lower(name) = ?", named.downcase ])
        raise Refused, "#{named} can't be rotated now. Reload the page" if rotates && !rotates.reload.rotatable?
        raise Refused, "Change ##{list_change.id} changes these keys already. Finish or reject it first" if list_change
        raise Refused, "There is no tenant yet" if (roots = Tenants::Roots.vm).empty?

        # The worker writes main's own list with it (Runs::ProposeJob#list_personal_key!).
        ChangeRequest.propose!(root: Tenants::Roots::NETWORK, kind: "ssh_key", title: "#{rotates ? 'Rotate' : 'Add'} SSH key #{named}", files: [ { "personal_keys" => { "add" => { "name" => named, "public_key" => key, "rotates" => rotates&.fingerprint }.compact, "roots" => roots, "lines" => [ "#{key} #{named}" ] } } ], actor:)
      end
    rescue ChangeRequest::Held => e
      raise Refused, e.message
    end

    # The open change of the keys on every instance, or nil: one at a time, since each writes their list.
    def list_change = ChangeRequest.pending.where(kind: "ssh_key").order(:id).first

    # Whether main's list was taken here once (Runs::SshKeysSync), so that whatever comes on it later was added here or is a stranger's.
    # In the audit log, since no key's own row lasts: they go when main no longer lists them.
    def taken? = AuditEvent.exists?(action: Audit::Actions::SSH_KEYS_TAKEN)

    # The keys main listed then that weren't the console's by name: a person's, also one the console signed in with at some time.
    def taken = AuditEvent.where(action: Audit::Actions::SSH_KEYS_TAKEN).order(:id).pick(:changeset)&.fetch("fingerprints")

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

    # Whether it is a key the console had before own, the one it has now: replaced, so it goes on no instance again. Never one that was a
    # person's already when main's list was taken, nor any before that.
    def earlier_console?(fingerprint, own: Integrations::InstanceAccess.current)
      fingerprint != own && !ConsoleKeyRotation.keeps?(fingerprint) && console_was?(fingerprint) && taken&.exclude?(fingerprint) == true
    end

    # Main's lines without those, and without a key that is being removed.
    def without_earlier(lines, own: Integrations::InstanceAccess.current)
      removing = personal.where.not(removing: nil).or(personal.where.not(off_since: nil)).pluck(:fingerprint) | ConsoleKeyRotation.going.keys
      lines.reject do |line|
        next false unless line.split(" ")[1]

        found = Integrations::InstanceAccess.fingerprint(line)
        removing.include?(found) || earlier_console?(found, own:)
      end
    end

    # The change that put a key on main, or nil: it was approved, so its key is nobody else's. An applied one counts for a day, in which a
    # plan of main from before it may still have dropped the key's row: a key put back on main long after it was taken off isn't known.
    def merged_with(public_key) = ChangeRequest.where(kind: "ssh_key").where.not(merge_sha: nil).where("state <> 'applied' OR merged_at > ?", 1.day.ago).where("files @> ?", [ { "personal_keys" => { "add" => { "public_key" => public_key } } } ].to_json).order(:id).last

    # The first of these lines, as main lists them, whose key nobody added here, or nil. A new console's are taken as they are.
    def unknown(lines)
      known = personal.where(stranger: false).pluck(:public_key)
      return if known.empty? && !taken?

      own = [ Integrations::InstanceAccess.current, *ConsoleKeyRotation.fingerprints ]
      without_earlier(lines, own: own.first).find do |line|
        key = line.split(" ").first(2).join(" ")
        known.exclude?(key) && own.exclude?(Integrations::InstanceAccess.fingerprint(key)) && merged_with(key).nil?
      end
    end

    # The key an applied change added, approved for every instance.
    def added_by(change)
      key = change.files.first["personal_keys"]["add"]
      personal.find_or_initialize_by(fingerprint: Integrations::InstanceAccess.fingerprint(key["public_key"])).tap do |row|
        row.update!(kind: "personal", name: key["name"], public_key: key["public_key"], made_by_label: change.requested_by_label, made_at: change.created_at, main_at: Time.current, everywhere_at: Time.current, off_since: nil, stranger: false)
        RemovedSshKey.where(fingerprint: row.fingerprint).delete_all
        next unless (old = change.rotates_key)

        RemovedSshKey.find_or_initialize_by(fingerprint: old).update!(name: key["name"], removed_on: Date.current)
        personal.where(fingerprint: old).delete_all
      end
    end

    # Main hasn't got the key that an applied change removed. The instances that still have it lose it.
    def removed!(change)
      entry = change.files.last["removed_keys"]["keys"].find { _1["fingerprint"] == change.removes_common }
      transaction do
        RemovedSshKey.find_or_initialize_by(fingerprint: entry["fingerprint"]).update!(name: entry["name"], removed_on: entry["on"])
        personal.where(fingerprint: entry["fingerprint"]).delete_all
      end
      take_off!
    end

    # A run in each tenant with an instance that is on and may still have one that goes.
    def take_off! = Tenants::Roots.vm.select { |tenant| losing(tenant).any? { _1.power_state != "off" } }.each { Runs.put_owed_keys!(_1, behind: true) }

    # The worker found the key on main's list, and that it can go: it comes off the instances from now on.
    def leave!(change)
      personal.where("removing ->> 'change' = ?", change.id.to_s).find_each { _1.update!(removing: _1.removing.merge("started" => true)) }
      take_off!
    end

    # A removal that was rejected or failed before its merge: the key stays on main, and its code counts for nothing any more. If it was
    # being taken off by then, it goes on no instance again without a code (Put it back), as nobody gave one for that.
    def kept!(change)
      personal.where("removing ->> 'change' = ?", change.id.to_s).find_each { _1.update!(removing: nil, **(_1.removing["started"] ? { everywhere_at: nil, off_since: Time.current } : {})) }
    end

    # Whoever gave the code whose removal this change is, or nil: only for the very key it takes off, asked for by that person, and within
    # a day (ADR 0001's exception). The caller holds the change's lock.
    def removal_allows(change)
      return ConsoleKeyRotation.removal_allows(change) if change.removes_consoles_key?

      asked = personal.lock.find_by(fingerprint: change.removes_common.to_s)&.removing or return
      return unless asked["change"] == change.id && Time.zone.parse(asked["at"]) > InstanceKey::REMOVAL_CODE.ago

      Operator.find_by(id: asked["by"]) if change.requested_by_type == "operator" && change.requested_by_id == asked["by"]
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

    private

    def refuse_twice!(found)
      other = personal.find_by(fingerprint: found)&.name || Instance.current.where("deploy_key ->> 'fingerprint' = ?", found).pick(:name)&.then { "#{_1}'s deploy key" }
      raise Refused, "That key is #{other} already" if other
      raise Refused, "That is the console's own key" if found == Integrations::InstanceAccess.current
    end
  end

  # The owner's other keys on every instance, of which one always stays: without it nobody gets in while the console is down.
  def others = self.class.given.where(stranger: false).where.not(id:).reject(&:earlier_console?)

  def removable? = removing.nil? && !earlier_console? && others.any?

  # The instances it goes from: every one.
  def self.instances = Instance.current.where(in_git: true, in_state: true).order(:name).to_a

  # Those where none of the others is known to be.
  def last_on = self.class.instances.reject { |instance| others.any? { instance.opened_by?(_1.fingerprint) } }

  # What Remove's dialog showed.
  def removal_as = Digest::SHA256.hexdigest([ fingerprint, *self.class.instances.map { [ _1.tenant, _1.name ] } ].to_json)

  # Takes it off every instance, and off main in a change of its own that the code approves (removal_allows), or Refused. The caller has
  # checked a new code. seen: removal_as of the page that code was given on. It comes off the instances once the worker has looked at main's
  # list (leave!): they don't wait for the change, nor it for them.
  def remove!(actor:, seen:)
    change = transaction do
      RequestLock.take
      lock!
      raise Refused, "#{name} is being removed already" if removing
      raise Refused, "That was the console's own key. Take it off main in a pull request" if earlier_console?
      raise Refused, "#{name} is the last of your keys. Add another first" if others.none?
      open = self.class.list_change and raise Refused, "Change ##{open.id} changes these keys already. Finish or reject it first"
      raise Refused, "The key or the instances are others by now. Check them again" unless seen == removal_as

      entry = { "fingerprint" => fingerprint, "name" => name, "on" => Date.current.iso8601 }
      files = [ { "personal_keys" => { "remove" => entry.slice("fingerprint", "name"), "roots" => Tenants::Roots.vm, "lines" => others.map { "#{_1.public_key} #{_1.name}" } } }, { "removed_keys" => { "keys" => [ entry ] } } ]
      ChangeRequest.propose!(root: Tenants::Roots::NETWORK, kind: "ssh_key", title: "Remove SSH key #{name}".first(120), files:, actor:).tap do |made|
        update!(removing: { "change" => made.id, "by" => actor.id, "at" => Time.current.utc.iso8601 })
        Audit.record(actor:, action: Audit::Actions::SSH_KEY_REMOVED, target_label: "SSH key #{name}", changes: { "fingerprint" => fingerprint })
      end
    end
    change
  rescue ChangeRequest::Held => e
    raise Refused, e.message
  end

  # Also while the one it took the place of is still on an instance: the new one may be wrong, and this is the way back in.
  def rotatable? = !stranger && removing.nil? && !earlier_console?

  # The change that takes it off main, or nil.
  def removal_change = removing && ChangeRequest.find_by(id: removing["change"])

  # The instances that aren't known to have it. It belongs on all of them.
  def missing = self.class.instances.reject { _1.opened_by?(fingerprint) }

  # Puts it on those, once it is approved for them: a run for each tenant that has one which is on, after one that is under
  # way, which may have begun before the approval. Returns the first.
  def put! = everywhere_at && missing.map(&:tenant).uniq.filter_map { Runs.put_owed_keys!(_1, behind: true) }.first

  # A key that main lists and nobody added here is one of the owner's after all: he gave a code for it. It goes on the instances that
  # are there too, as one added here does.
  def known!(actor:)
    transaction do
      update!(stranger: false, made_by_label: actor.email, made_at: Time.current, everywhere_at: Time.current, off_since: nil)
      Audit.record(actor:, action: Audit::Actions::SSH_KEY_KNOWN, target_label: "SSH key #{name}", changes: { "fingerprint" => fingerprint })
    end
  end

  # Whether it is one the console had before the key it has now. Main lists it still.
  def earlier_console? = self.class.earlier_console?(fingerprint)
end
