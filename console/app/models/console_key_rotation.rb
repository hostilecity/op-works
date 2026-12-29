require "open3"

# Rotating the console's own SSH key (SSH-KEYS; docs/backlog/specs/ssh-keys.md, "The console's own"). One at a time, and each step is
# recorded, so that it goes on wherever it was stopped (go_on!, every few minutes and after each run that is a part of it):
#
#   asked     its change waits: the worker made the pair and sealed the private half here, and nowhere else is it
#   putting   approved: the new key goes on each instance (Runs::SshKeysJob), then the console signs in with it alone (Runs::ConsoleKeyJob)
#   switched  that worked on all, so it is the console's key. The old one is kept, on the instances and here, until a backup has the new one
#   clearing  the old one comes off each instance and off main, then its private half is deleted
#   stopping  it was stopped while the new one was being put there: that one comes off again
#
# At every step each instance has a key whose private half the console has: until the switch the old one is on all of them, and from the
# switch on the new one is.
class ConsoleKeyRotation < ApplicationRecord
  ENDED = %w[finished stopped].freeze
  NAMES = { "clearing" => "Console's old key", "stopping" => "Console's new key" }.freeze
  # Until a step that failed is tried again by itself, and until another backup is.
  AGAIN = 1.hour
  BACKUP_AGAIN = 1.day
  # How long a run that signs in may take before another is started in its place, if it was stopped.
  RESUME = 10.minutes

  self.filter_attributes += %i[old_box new_box]

  class << self
    def current = where.not(state: ENDED).first

    # Why it can't be rotated now, or nil. The instance is the console's own, or nil: where to set its backup up.
    def refusal
      return "Test Instance access in Settings, Integrations first" unless Integrations::InstanceAccess.current
      return "Its key is being rotated" if current
      return "There is no instance yet" if SshKey.instances.empty?
      return "Set up a backup of the console's database first" unless console && BackupPolicy.new(instance: console).then { _1.applied && _1.backup_method != "none" }

      check = BackupCheck.latest(console.tenant, console.name, "status")
      return "Waits for the first backup of the console's database" if check.nil? || check.state == "waiting"

      "The last backup check of the console's database didn't pass" unless covers?(check)
    end

    # The console's own instance, or nil when it isn't one it knows.
    def console = SshKey.instances.find { MoveRequest.console_vm?(_1) }

    # Whether a check found a good backup of this very database. pgBackRest has every database of its server.
    def covers?(check) = check.ok? && check.last_backup_at.present? && (check.backup_method != "pg_dump" || check.details.to_h.key?(connection.current_database))

    # Asks for it: its change, which waits for an approval, or SshKey::Refused.
    def start!(actor:)
      transaction do
        RequestLock.take
        raise SshKey::Refused, "No key can be changed yet" unless SshKey.addable?

        refusal&.then { raise SshKey::Refused, _1 }
        open = SshKey.list_change and raise SshKey::Refused, "Change ##{open.id} changes these keys already. Finish or reject it first"

        key = Integrations::InstanceAccess.public_key
        old = Integrations::InstanceAccess.fingerprint(key)
        # The worker makes the pair, and writes main's own list with it (Runs::ProposeJob#list_personal_key!).
        change = ChangeRequest.propose!(root: Tenants::Roots::NETWORK, kind: "ssh_key", title: "Rotate the console's SSH key", files: [ { "personal_keys" => { "add" => { "name" => Runs::ConsoleKey::COMMENT, "console" => true, "rotates" => old }, "roots" => Tenants::Roots.vm, "lines" => [ "#{key} #{Runs::ConsoleKey::COMMENT}" ] } } ], actor:)
        create!(old_public_key: key, old_fingerprint: old, change_request_id: change.id)
        change
      end
    rescue ChangeRequest::Held => e
      raise SshKey::Refused, e.message
    end

    # Goes on with the one that is under way, if there is something to do.
    def go_on! = current&.go_on!

    def go_on_later! = current && ConsoleKeyRotationJob.perform_later

    # A change of the keys ended, whichever way.
    def settle!(change) = current&.then { _1.go_on! if [ _1.change_request_id, _1.removal_change_id ].include?(change.id) }

    # The key that is coming off every instance, and its name, or nothing.
    def going = current&.going.to_h

    # Its two keys, which are nobody else's on main and on the instances.
    def fingerprints = current&.then { [ _1.old_fingerprint, _1.new_fingerprint ].compact }.to_a

    # Whether it is the old one, while instances still need it: an instance that is made meanwhile has both.
    def keeps?(fingerprint) = current&.then { !_1.going? && _1.old_fingerprint == fingerprint } || false

    # Whoever approves the change that takes one of the two off main (ADR 0001): the approval of the rotation covers the old key's, however
    # long an instance was off. For the new one's, after Stop, the code that was given for that counts, for a day as any.
    def removal_allows(change)
      rotation = current or return
      return unless rotation.removal_change_id == change.id && rotation.going.key?(change.removes_common)
      return if rotation.state == "stopping" && !rotation.approved_at&.after?(InstanceKey::REMOVAL_CODE.ago)

      Operator.find_by(id: rotation.approved_by_id)&.then { _1 if _1.allowlisted? && change.requested_by_id == _1.id }
    end

    # The instances that a rotation went on without, once the console has no key for them any more.
    def left_out
      last = where(state: %w[switched clearing finished]).order(:id).last or return []
      return [] unless last.new_fingerprint == Integrations::InstanceAccess.current

      SshKey.instances.select { last.given_up.include?(_1.id) && !_1.opened_by?(last.new_fingerprint) }
    end

    # Those too that the console got into with its key when it switched, and that refuse it now: a snapshot from before the switch has only
    # the old one. One whose keys were never read isn't known to lack it.
    def shut_out
      last = where(state: %w[switched clearing finished]).order(:id).last or return []
      return [] unless last.new_fingerprint == Integrations::InstanceAccess.current

      SshKey.instances.select { |instance| instance.refuses_console? || (last.state != "finished" && instance.ssh_keys && !instance.opened_by?(last.new_fingerprint) && last.given_up.exclude?(instance.id)) } | left_out
    end

    # Of a tenant's instances that lose a key: the console's own waits until the others have lost it.
    def in_turn(losing) = current&.going? ? losing & (losing.reject { MoveRequest.console_vm?(_1) } | current.in_turn(current.holding)) : losing
  end

  def change = ChangeRequest.find_by(id: change_request_id)

  def removal_change = removal_change_id && ChangeRequest.find_by(id: removal_change_id)

  def going? = NAMES.key?(state)

  def going = { "clearing" => { old_fingerprint => NAMES["clearing"] }, "stopping" => { new_fingerprint => NAMES["stopping"] } }.fetch(state, {})

  # Those it waits for: every one, but those it goes on without. One that the console has no sign-in on record for may have been off since
  # before it kept any, so only he can say that it isn't waited for (finish_without!).
  def instances = SshKey.instances.reject { given_up.include?(_1.id) }

  # Those that aren't known to have the new key.
  def missing = instances.reject { _1.opened_by?(new_fingerprint) }

  # Those that are on and still have the key that comes off.
  def holding = instances.select { _1.power_state != "off" && _1.opened_by?(going.keys.first) }

  # The tenant's of those that it is their turn to get it.
  def owed(tenant) = state == "putting" ? in_turn(missing).select { _1.tenant == tenant } : []

  # Of the instances that have work to do: the console's own comes after all others that can be reached.
  def in_turn(waiting)
    own, others = waiting.partition { MoveRequest.console_vm?(_1) }
    others.any? { _1.power_state != "off" && _1.ssh_keys_note.nil? } ? others : others + own
  end

  # Worker only. The pair, made once: a run that was stopped after it goes on with it. The private half never leaves the worker but
  # sealed to it.
  def made!
    with_lock do
      raise Runs::Failure.new("refused", "the rotation has ended: nothing was pushed") unless state == "asked"

      unless new_box
        private_key, public_key = self.class.pair
        integration = Integration.for("vm_access")
        update!(new_public_key: public_key, new_fingerprint: Integrations::InstanceAccess.fingerprint(public_key), new_box: CredentialBox.seal(private_key, context: integration.catalog.context(integration.settings)))
      end
      new_public_key
    end
  end

  # [private, "type body"].
  def self.pair
    Dir.mktmpdir("console-key") do |dir|
      path = File.join(dir, "key")
      _out, status = Open3.capture2e("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", Runs::ConsoleKey::COMMENT, "-f", path)
      raise Runs::Failure.new("error", "ssh-keygen couldn't make a key: nothing was pushed") unless status.success?

      [ File.read(path), File.read("#{path}.pub").split(" ").first(2).join(" ") ]
    end
  end

  # Worker only: the new private half.
  def new_key = Integration.for("vm_access").then { CredentialBox.open(new_box, context: _1.catalog.context(_1.settings)) }

  # Goes on from where it is. Nothing here needs a key: what does is a run.
  def go_on!
    with_lock { ENDED.include?(state) ? nil : send("go_on_#{state}") }
  end

  # The console signed in with the new key alone on these, and couldn't on those.
  def confirmed!(signed_in, failed) = with_lock { update!(confirmed: (confirmed | signed_in.map(&:id)) - failed.map(&:id)) }

  # Those that it hasn't, or that haven't got the key any more, as after a snapshot was restored.
  def unconfirmed = instances.reject { confirmed.include?(_1.id) && _1.opened_by?(new_fingerprint) }

  # Makes the new key the console's, in the place of the old one, which is kept sealed here. Only when the console signed in with it alone
  # on every instance. results: what Instance access's own test says of it.
  def switch!(results:)
    with_lock do
      raise Runs::Failure.new("refused", "the rotation was stopped meanwhile: the console keeps its key") unless state == "putting"
      raise Runs::Failure.new("refused", "#{unconfirmed.map(&:name).to_sentence} hasn't let the new key in yet: the console keeps its key") if unconfirmed.any?

      integration = Integration.for("vm_access").lock!
      held = Integrations::Checks::VmAccess.public_key(integration.credential)
      raise Runs::Failure.new("refused", "Instance access has another key than the one this rotation began with: nothing was changed") unless held && Integrations::InstanceAccess.fingerprint(held) == old_fingerprint
      raise Runs::Failure.new("check_failed", "the new key didn't pass Instance access's test: the console keeps its key") unless Integration.passed?(results)

      now, box = Time.current, CredentialBox.seal(new_key, context: integration.catalog.context(integration.settings))
      update!(state: "switched", old_box: integration.credential_box, new_box: nil, switched_at: now, note: nil, next_try_at: nil)
      # No test of the old key can speak for this one any more.
      integration.update!(credential_box: box, credential_set_at: now, credential_expires_at: nil, last_check_run_id: nil, last_checked_at: now, last_success_at: now, last_check_state: "passed", check_results: results)
      [ old_fingerprint, new_fingerprint ].each { SshKey.console_seen!(_1) }
      Instance.where(id: instances.map(&:id)).update_all(console_key: new_fingerprint)
      Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::CONSOLE_KEY_SWITCHED, target_label: "Console's SSH key", changes: { "fingerprint" => [ old_fingerprint, new_fingerprint ] })
    end
  end

  # A step that didn't work, and why: tried again after a while, or when he says so.
  def failed!(why, again: AGAIN) = update!(note: why.to_s.delete_suffix(".").first(300), next_try_at: again.from_now)

  def try_again!
    with_lock { update!(note: nil, next_try_at: nil, backup_run_id: (backup_run_id unless state == "switched")) }
    going? ? SshKey.take_off! : put!
    go_on!
  end

  # Asks once more to take the key off main, after that was rejected or failed: with a new code, which counts from now on.
  def remove_again!(actor:)
    with_lock do
      return unless going? && removal_ended?

      update!(note: nil, next_try_at: nil, removal_change_id: nil, approved_by_id: actor.id, approved_at: Time.current)
      Audit.record(actor:, action: Audit::Actions::SSH_KEY_REMOVED, target_label: going.values.first, changes: { "fingerprint" => going.keys.first })
    end
    go_on!
  end

  # Whether the change that takes the key off main can't go on.
  def removal_ended? = removal_change_id.present? && !removal_change&.then { _1.applied? || _1.pull_live? }

  # Those it could be finished without: each is off, or was tried and why it didn't work is known, and every other one has let the new key
  # in. Never the console's own, whose backup comes next.
  def without
    left = unconfirmed
    return [] if state != "putting" || left == instances || left.any? { MoveRequest.console_vm?(_1) || (_1.power_state != "off" && _1.ssh_keys_note.nil?) }

    Run.exists?(job_type: %w[ssh_keys console_key], state: %w[queued running]) ? [] : left
  end

  # What the dialog showed.
  def without_as = Digest::SHA256.hexdigest([ id, *without.map(&:id) ].to_json)

  # Goes on without them, for whoever gave a code for that.
  def finish_without!(actor:, seen:)
    with_lock do
      raise SshKey::Refused, "The instances that are left are others by now. Check them again" unless without.any? && seen == without_as

      names = without.map(&:name)
      update!(given_up: given_up | without.map(&:id), approved_by_id: actor.id, approved_at: Time.current, note: nil, next_try_at: nil)
      Audit.record(actor:, action: Audit::Actions::CONSOLE_KEY_WITHOUT, target_label: "Console's SSH key", changes: { "without" => names })
    end
    go_on!
  end

  # Until the switch: the new key comes off again where it was put, and its private half is deleted at once.
  def stop!(actor:)
    with_lock do
      raise SshKey::Refused, "The new key is the console's by now: it can only be finished" unless state == "putting"

      update!(state: "stopping", new_box: nil, approved_by_id: actor.id, approved_at: Time.current, note: nil, next_try_at: nil)
      Audit.record(actor:, action: Audit::Actions::CONSOLE_KEY_STOPPED, target_label: "Console's SSH key", changes: { "fingerprint" => new_fingerprint })
    end
    SshKey.take_off!
    go_on!
  end

  # The run that signs in with the new key, while there is one.
  def signing_in = Run.where(job_type: "console_key", state: %w[queued running]).last

  def backup_run = backup_run_id && Run.find_by(id: backup_run_id)

  private

  def waits? = next_try_at&.future?

  def go_on_asked
    asked = change
    return approved! if asked&.applied?

    return if asked&.pull_live?
    return end!("stopped") unless asked&.merged?

    update!(state: "stopping", new_box: nil) # main has the new key, so it comes off there, with an approval of its own
    propose_removal!
  end

  def approved!
    update!(state: "putting", approved_by_id: Operator.find_by(email: change.approved_by_label)&.id, approved_at: change.approved_at)
    put!
  end

  # A run in each tenant with an instance that is on, and whose turn it is.
  def put! = state == "putting" && in_turn(missing).reject { _1.power_state == "off" }.map(&:tenant).uniq.each { Runs.put_owed_keys!(_1) }

  # A run signs in with the new key where it is on, and switches once that worked everywhere.
  def go_on_putting
    put_on_those_back! if missing.any?
    return if waits? || signing_in || (unconfirmed.any? && unconfirmed.none? { _1.power_state != "off" && _1.opened_by?(new_fingerprint) })

    update!(next_try_at: RESUME.from_now)
    Runs.start!(job_type: "console_key", parameters: {}, actor: Audit::SYSTEM)
  end

  # One that was off when it was tried, or that hasn't been tried yet. One that failed is tried again once a day, or when he says so.
  def put_on_those_back!
    due = in_turn(missing).select { _1.power_state != "off" && [ nil, Runs::SshKeysJob::OFF ].include?(_1.ssh_keys_note) }
    due.map(&:tenant).uniq.each { |tenant| Runs.put_owed_keys!(tenant) unless Run.exists?(job_type: "ssh_keys", state: %w[queued running], root: tenant) }
  end

  # The backup that has the new key in it, then its check.
  def go_on_switched
    return if waits?

    own = self.class.console or return failed!("The console's own instance isn't among those it knows")
    run = backup_run
    return back_up!(own) if run.nil?
    return unless run.finished?
    return backup_failed!("The backup failed: #{run.why&.sentence || run.failure_text}") unless run.succeeded?

    check = BackupCheck.latest(own.tenant, own.name, "status")
    return Runs.check_backups!(tenant: own.tenant, name: own.name, actor: Audit::SYSTEM) unless check && check.checked_at > run.finished_at
    return backup_failed!([ "The backup didn't pass its check", check.problems.first ].compact.join(": ")) unless self.class.covers?(check) && check.last_backup_at >= run.started_at
    return if missing_since? || works_with_the_old?

    update!(state: "clearing", note: nil)
    SshKey.take_off!
    propose_removal!
  end

  def back_up!(own)
    run = Runs.back_up_now!(tenant: own.tenant, name: own.name, actor: Audit::SYSTEM)
    update!(backup_run_id: run.id, note: nil) if run # none while another runs, which may have begun before the switch
  rescue Runs::Rebooting => e
    failed!(e.message, again: RESUME)
  end

  def backup_failed!(why)
    failed!(why, again: BACKUP_AGAIN)
    update!(backup_run_id: nil)
  end

  # An instance without the new key keeps the old one, and so does the console.
  def missing_since? = missing.any? && failed!("#{missing.map(&:name).to_sentence} #{missing.one? ? "doesn't" : "don't"} have the new key")

  # A run that began before the switch signs in with the old key until it ends.
  def works_with_the_old? = Run.where(state: "running", parked_until: nil, started_at: ..switched_at).exists?

  def go_on_clearing = go_on_taking_off("finished")

  def go_on_stopping = go_on_taking_off("stopped")

  def go_on_taking_off(ended)
    return if waits?
    return propose_removal! if removal_change_id.nil?
    return removal_ended? && failed!("The change that takes it off main was #{removal_change&.state == 'rejected' ? 'rejected' : 'not finished'}", again: BACKUP_AGAIN) unless removal_change&.applied?
    return if state == "clearing" && missing_since?

    there = holding
    return end!(ended) if there.empty?

    update!(note: nil, next_try_at: nil) if note # what it said is over

    in_turn(there).select { _1.ssh_keys_note.nil? }.map(&:tenant).uniq.each { Runs.put_owed_keys!(_1) } unless Run.exists?(job_type: "ssh_keys", state: %w[queued running])
  end

  # In the name of whoever's code it is.
  def propose_removal!
    RequestLock.take
    by = Operator.find_by(id: approved_by_id || change.requested_by_id) or return failed!("Nobody's approval stands for taking it off main")
    return if SshKey.list_change # another key's, which is finished first

    fingerprint, name = going.first
    entry = { "fingerprint" => fingerprint, "name" => name, "on" => Date.current.iso8601 }
    stays = state == "clearing" ? new_public_key : old_public_key
    files = [ { "personal_keys" => { "remove" => entry.slice("fingerprint", "name").merge("console" => true), "roots" => Tenants::Roots.vm, "lines" => [ "#{stays} #{Runs::ConsoleKey::COMMENT}" ] } }, { "removed_keys" => { "keys" => [ entry ] } } ]
    update!(removal_change_id: ChangeRequest.propose!(root: Tenants::Roots::NETWORK, kind: "ssh_key", title: "Take the #{name.sub("Console's", "console's")} off main", files:, actor: by).id, note: nil, next_try_at: nil)
  rescue ChangeRequest::Held => e
    failed!(e.message)
  end

  # The private half that no instance needs any more goes with it.
  def end!(as)
    update!(state: as, old_box: nil, new_box: nil, note: nil, next_try_at: nil)
    Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::CONSOLE_KEY_ENDED, target_label: "Console's SSH key", changes: { "state" => as })
  end
end
