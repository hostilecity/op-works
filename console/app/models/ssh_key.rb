# A public key that may sign in to instances (SSH-KEYS; docs/backlog/specs/ssh-keys.md). Never a private one.
#
# personal: one main lists in admin_ssh_public_keys but the console's own, as the worker last read it (Runs::SshKeysSync),
# by its comment. On every new and rebuilt instance.
#
# deploy: a tenant's one deploy key, on the tenant's new and rebuilt instances. Its pair is made in the browser, and only
# this half is sent. made_by_label and made_at: who made it and when; none when main has a key nobody made here. main_at:
# since when main has its file (Generated::DeployKeyFile), which the next change that makes an instance writes until then.
# everywhere_at: since when it is approved for the instances that were there (Runs::SshKeysJob). removing_at: since when it is
# being removed. used_at: when it was first on an instance. Until then it isn't trusted for being here: saving it takes no code, so Review
# and each approval say who made it and when, and it can be replaced.
class SshKey < ApplicationRecord
  belongs_to :removed_by, class_name: "Operator", optional: true

  # Said to whoever pasted or made it. Never has what was typed.
  class Refused < StandardError; end

  PRIVATE = /PRIVATE KEY/
  NOT_A_KEY = "That isn't a public key. Paste the whole line, such as ssh-ed25519 AAAA…".freeze
  ITS_PRIVATE_HALF = "That's a private key. It wasn't kept. Paste the one that ends in .pub".freeze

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
      key = read(public_key)
      named = name.to_s.strip
      raise Refused, "Give it a name of letters, digits, spaces and . _ @ -" unless Generated::PersonalKeysFile::NAME.match?(named)

      transaction do
        RequestLock.take
        refuse_twice!(Integrations::InstanceAccess.fingerprint(key), everywhere: true)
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
      removed_from_main!(change)
      keys = change.files.filter_map { _1.is_a?(Hash) && _1.dig("deploy_key", "public_key") }
      deploy.where(tenant: change.root, public_key: keys, main_at: nil).update_all(main_at: Time.current) if keys.any?
    end

    # What a change that makes or rebuilds an instance in tenant writes: the key's file, while main hasn't got it.
    def files_for(tenant)
      row = deploy_of(tenant)
      row && row.main_at.nil? ? [ { "deploy_key" => { "tenant" => tenant, "public_key" => row.public_key } } ] : []
    end

    # Those being removed that a run tried to take off every instance: their change, which takes them off main, one at a time, since
    # each writes the list of removed keys. waits: how long one whose run never got to its instances is waited for.
    def finish_removals!(waits: 1.hour)
      deploy.where.not(removing_at: nil).order(:removing_at).each do |key|
        break if ChangeRequest.where(kind: "deploy_key", state: %w[proposing applying]).any?(&:removes_key?) # one that waits for him holds up no other
        next if key.removal_change

        key.propose_removal! if key.removing_at < waits.ago || SshKeyRemoval.pending.where(fingerprint: key.fingerprint, note: nil).none?
      end
    end

    # main hasn't got the key that a merged change removed.
    def removed_from_main!(change)
      deploy.where(tenant: change.root).where.not(removing_at: nil).each(&:gone!) if change.removes_key?
    end

    # What a reject of its removal comes to: main has the key still, or hasn't.
    def removal_rejected!(change) = change.merged? ? removed_from_main!(change) : kept!(change)

    # A rejected removal ends what the code allowed: the key stays, and goes on nothing by itself. Where it came off already, the
    # tenant's Settings offers to add it.
    def kept!(change)
      deploy.where(tenant: change.root, removing_at: ..change.created_at).each(&:keep!)
    end

    private

    def refuse_taken!(tenant, row, replaces)
      return if row.nil? && replaces.nil?
      raise Refused, "#{tenant.name}'s deploy key is being removed. Try again once that is done" if row&.removing_at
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

  # A key that main lists and nobody added here is one of the owner's after all: he gave a code for it.
  def known!(actor:)
    transaction do
      update!(stranger: false, made_by_label: actor.email, made_at: Time.current)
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
      raise Refused, "#{tenant}'s deploy key is being removed" if removing_at
      raise Refused, "main hasn't got #{tenant}'s deploy key yet" unless main_at
      raise Refused, "The key or the instances are others by now. Check them again" unless seen == seen_as

      update!(everywhere_at: Time.current)
      Audit.record(actor:, action: Audit::Actions::DEPLOY_KEY_PUT, target: Tenant.find_by!(key: tenant), changes: { "fingerprint" => fingerprint, "instances" => missing.map(&:name) + moving_in })
      Runs.put_keys!(tenant:, actor:)
    end
  end

  # The instances of other tenants that are known to have it: one that moved kept it (SSH-KEYS).
  def elsewhere = Instance.current.where.not(tenant:).opened_with(fingerprint).order(:name).to_a

  # What a page showed of those.
  def elsewhere_as = Digest::SHA256.hexdigest([ fingerprint, *elsewhere.map { [ _1.tenant, _1.name ] } ].to_json)

  # The instances that Remove goes over: its tenant's, whatever is known of their keys, and those elsewhere that have it.
  def removed_from = Instance.current.where(tenant:, in_git: true, in_state: true).order(:name).to_a + elsewhere

  # What Remove's dialog showed.
  def removal_as = Digest::SHA256.hexdigest([ fingerprint, *removed_from.map { [ _1.tenant, _1.name ] } ].to_json)

  # Asked for with a code, for the key and the instances the dialog named, or Refused. From here on no instance is made with it. It comes
  # off the instances that answer, then its change takes it off main; the rest lose it later (SshKeyRemoval).
  def remove!(actor:, seen:)
    transaction do
      RequestLock.take
      lock!
      raise Refused, "#{tenant}'s deploy key is being removed already" if removing_at
      raise Refused, "main hasn't got #{tenant}'s deploy key, so there is nothing to remove" unless main_at
      raise Refused, "#{tenant}'s deploy key is being added to instances now. Wait until that has ended" if adding
      raise Refused, "Change ##{carried_by.id} has this key. Finish or reject it first" if carried_by
      raise Refused, "The key or the instances are others by now. Check them again" unless seen == removal_as

      instances = removed_from
      Audit.record(actor:, action: Audit::Actions::DEPLOY_KEY_REMOVED, target: Tenant.find_by!(key: tenant), changes: { "fingerprint" => fingerprint, "instances" => instances.map(&:name) })

      update!(removing_at: Time.current, removed_by: actor, everywhere_at: nil)
      instances.each { |instance| SshKeyRemoval.pending.find_or_initialize_by(instance:, fingerprint:).update!(key_name: file_name, asked_by_label: actor.email, note: nil) }
      instances.map(&:tenant).uniq.each { Runs.take_keys_off!(tenant: _1, actor:) }
      propose_removal! if instances.empty?
    end
  end

  # Its change failed: another, for a new code, whose approval that one is.
  def remove_again!(actor:)
    transaction do
      RequestLock.take
      lock!
      raise Refused, "#{tenant}'s deploy key isn't waiting to be removed again. Reload the page" unless removing_at && removal_change&.failed? && !removal_change.merged?

      Audit.record(actor:, action: Audit::Actions::DEPLOY_KEY_REMOVED, target: Tenant.find_by!(key: tenant), changes: { "fingerprint" => fingerprint, "instances" => [] })
      update!(removing_at: Time.current, removed_by: actor)
      propose_removal!
    end
  end

  # It is off main: an instance that still has it, or was being made with it when Remove was pressed, loses it too.
  def gone!
    by = removed_by&.email || "System"
    destroy!
    SshKeyRemoval.ask_again!(Instance.current.opened_with(fingerprint), fingerprint:, key_name: file_name, by:)
  end

  # It isn't removed after all: no instance is still to lose it. Another tenant's that has it is named again, with Remove.
  def keep!
    SshKeyRemoval.pending.where(fingerprint:).delete_all
    update!(removing_at: nil, removed_by: nil)
  end

  # Whether its removal goes on without him: not once its change waits for an approval or failed.
  def removal_goes_on? = removing_at.present? && !removal_change&.waiting_for_approval? && !removal_change&.failed?

  # Whether the code that was given for the removal approves change: this very key, this removal and its person, within a day.
  REMOVAL_CODE = 1.day
  def removal_allows?(change)
    removing_at.present? && removing_at > REMOVAL_CODE.ago && removal_change == change && fingerprint == change.files.last.dig("removed_keys", "keys").last["fingerprint"] &&
      removed_by.present? && change.requested_by_type == "operator" && change.requested_by_id == removed_by_id
  end

  # The newest change that takes it off main, or nil before there is one.
  def removal_change = removing_at && ChangeRequest.where(kind: "deploy_key", root: tenant, created_at: removing_at..).where.not(state: "superseded").order(:id).select(&:removes_key?).last

  # As whoever gave the code, whose approval it is (Runs::ProposeJob#approve_removal!).
  def propose_removal!
    entry = { "fingerprint" => fingerprint, "name" => file_name, "tenant" => tenant, "on" => removing_at.utc.to_date.iso8601 }
    files = [ { "delete" => Generated::DeployKeyFile.path_for(tenant) }, { "removed_keys" => { "keys" => [ entry ] } } ]
    # In a savepoint, so that what is refused here leaves the caller's transaction as it was.
    self.class.transaction(requires_new: true) { ChangeRequest.propose!(root: tenant, kind: "deploy_key", title: "Remove #{tenant}'s deploy key", files:, actor: removed_by || Audit::SYSTEM) }
  rescue ChangeRequest::Held, ActiveRecord::RecordNotUnique
    nil # a move holds the tenant, and the daily run tries again; or there is one already
  end

  # What a page showed of it: the key, and the instances without it.
  def seen_as = Digest::SHA256.hexdigest([ fingerprint, *missing.map(&:name), *moving_in ].to_json)

  # The instances that an open change moves into the tenant: they get it too once they are there.
  def moving_in = ChangeRequest.pending.where(kind: "move", root: tenant).order(:id).map(&:instance_name)

  # The change that puts it on main and then on the tenant's instances, for one that main hasn't got.
  def propose!(actor:)
    transaction do
      RequestLock.take
      reload
      raise Refused, "#{tenant}'s deploy key is being removed" if removing_at
      raise Refused, "main has #{tenant}'s deploy key already. Reload the page" if main_at
      raise Refused, "Change ##{carried_by.id} has this key. Finish or reject it first" if carried_by
      raise Refused, "#{tenant} has no instances to add it to" if missing.empty?

      ChangeRequest.propose!(root: tenant, kind: "deploy_key", title: "Add #{tenant}'s deploy key", files: self.class.files_for(tenant), actor:)
    end
  rescue ChangeRequest::Held => e
    raise Refused, e.message
  end

  # What a run calls it.
  def said = tenant ? "#{tenant}'s deploy key" : name

  # Its private half's file, as the browser names it.
  def file_name = "#{tenant}-deploy-key"

  # The tenant's instances known to have it, and the others.
  def spread(instances) = instances.partition { _1.opened_by?(fingerprint) }
end
