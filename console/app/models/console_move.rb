# The console's own VM, moved into a tenant by hand (CONSOLE-MOVE-RUNBOOK, ADR 0023 point 5): the worker that would run
# the move runs on it, so the owner runs the same steps from a laptop with tf-config/bin/tf, following
# docs/runbooks/move-console-to-tenant.md. This does the two parts that only the console can do, from a shell on it:
#
# - write_files!: the move's files, written into a checkout by the console's own generator (MoveRequest#files, rendered
#   by ChangeRequest#file_operations and written by Generated::Writer), exactly as a move's propose run writes them, so
#   nothing is typed by hand. MoveRequest's refusals all apply, but the console's own.
# - record!: once its card is on the target's port group and the source forgot it, its records move to the target, as a
#   move's step 5 does (Instance.move_records!), audited, and its tidy change is proposed, as after a move's run: its
#   propose run waits for the worker. Its access file as the move wrote it is recorded as an applied change, so
#   ChangeRequest.access_state reads what main has.
# - record_back!: the records moved back, for a rollback after record! (the runbook's stopping point E).
#
# Both refuse unless runs are paused (DeployPause), so no plan sees the console half-moved.
#
# Only for config/console.yml console_vm: every other VM moves from its Settings tab.
class ConsoleMove
  class Refused < StandardError; end

  attr_reader :name, :source, :target_key

  # name: the VM's, which must be console_vm's. target: the new tenant's key. The source is console_vm's tenant, or,
  # once console_vm names the target, the tenant record! moved it from.
  def initialize(name:, target:)
    vm = Rails.configuration.x.console[:console_vm].to_h.transform_keys(&:to_s)
    raise Refused, "#{name} isn't the console's own VM (console_vm is #{vm['name']}): every other VM moves from its Settings tab" unless vm["name"] == name.to_s

    @name, @target_key = name.to_s, target.to_s
    @source = vm["tenant"] == @target_key ? recorded&.changeset&.fetch("from", nil) || vm["tenant"] : vm["tenant"]
  end

  # The operator an ACTOR email names, for the audit log, or the system when none is given.
  def self.actor(email)
    return Audit::SYSTEM if email.blank?

    Operator.find_by(email: email.to_s.strip.downcase) or raise Refused, "No operator #{email}: pass ACTOR=<an operator's email>, or none"
  end

  # Writes the move's files into the checkout at root, which must be main's. record_id: the DNS record's import ID,
  # <zone id>/<record id>, from the source's state. Returns [[result, path]], in the order the files were written.
  def write_files!(root:, record_id:)
    form = MoveRequest.new(instance: instance!, target: target_key, by_hand: true)
    raise Refused, form.errors.full_messages.to_sentence unless form.valid?

    repo = Pathname(root)
    raise Refused, "#{root} has no #{instance!.instance_file}: pass ROOT=<a checkout of main>" unless repo.join(instance!.instance_file).file?

    files = form.files.map do |file|
      next file.merge("import" => file["import"].merge("record_id" => record_id.to_s)) if file.key?("import")
      next file unless file.key?("services")

      file.merge("services" => file["services"].merge("content" => services(repo)))
    end
    writer = Generated::Writer.new(repo)
    ChangeRequest.new(root: form.target.key, source_root: source, kind: "move", files:).file_operations.map do |operation, target|
      operation == :write ? [ writer.write(target), target.path ] : [ writer.delete(target), target ]
    end
  rescue Generated::Refused, ArgumentError => e
    raise Refused, e.message
  end

  # Moves its records to the target, once the target's state holds it and the source's doesn't; records its access file
  # as the move wrote it (merge_sha: the hand pull request's merge commit, if known); and proposes the tidy change, all
  # or none. Returns the tidy change.
  def record!(actor: Audit::SYSTEM, merge_sha: nil)
    paused!
    tenant = Tenant.current.networked.find_by(key: target_key)
    raise Refused, "#{target_key} isn't a ready new tenant" unless tenant&.ready?
    raise Refused, "#{name} is already in tenant #{tenant.name}'s records" if Instance.current.exists?(tenant: tenant.key, name:)
    raise Refused, "MERGE_SHA must be the hand pull request's 40-character merge commit" unless merge_sha.blank? || merge_sha.to_s.match?(/\A\h{40}\z/)

    vm = instance!
    form = MoveRequest.new(instance: vm, target: tenant.key, by_hand: true)
    after = form.access_after
    ChangeRequest.transaction do
      access = access_change!(actor, after, merge_sha) if after && after != form.access_before
      Instance.move_records!(name:, from: source, to: tenant.key)
      Audit.record(actor:, action: Audit::Actions::MOVE_RECORDED_BY_HAND, target: vm.reload,
                   changes: { "from" => source, "to" => tenant.key, "access_change" => access&.id }.compact)
      propose_tidy!(actor:)
    end
  end

  # The tidy change: deletes the import and removed files. Proposed by record!, and again by hand if it was closed:
  #   bin/rails runner 'ConsoleMove.new(name: "console", target: "platform").propose_tidy!'
  def propose_tidy!(actor: Audit::SYSTEM)
    raise Refused, "The tidy change ##{ChangeRequest.pending_tidy_for(name).id} is still open" if ChangeRequest.pending_tidy_for(name)

    ChangeRequest.propose!(root: target_key, source_root: source, kind: "tidy", actor:, title: "Tidy the console's move by hand: #{name}'s import and removed files",
                           files: [ { "delete" => Generated::MoveFiles::ImportFile.path_for(target_key, name) },
                                    { "delete" => Generated::MoveFiles::RemovedFile.path_for(source, name) } ])
  end

  # Moves its records back to the source, for a rollback after record!, and its access file back as it was before, all
  # or none, audited. Returns the instance.
  def record_back!(actor: Audit::SYSTEM)
    paused!
    vm = Instance.current.find_by(tenant: target_key, name:) or raise Refused, "No instance #{name} in tenant #{target_key}'s records: nothing to move back"
    if (tidy = ChangeRequest.pending_tidy_for(name))
      raise Refused, "The tidy change ##{tidy.id} is still open: reject it on its page first"
    end

    ChangeRequest.transaction do
      access = (id = recorded&.changeset&.fetch("access_change", nil)) && ChangeRequest.find_by(id:)
      if access # a row record! made only when the console had an access file before
        before = ChangeRequest.merged_newest_first.touching_access_of(name).where.not(id: access.id).first&.access_state_for(name)
        access_change!(actor, before, nil, back: true) if before
      end
      Instance.move_records!(name:, from: target_key, to: source)
      Audit.record(actor:, action: Audit::Actions::MOVE_RECORDED_BY_HAND, target: vm.reload, changes: { "from" => target_key, "to" => source })
    end
    vm
  end

  private

  def paused!
    raise Refused, "Runs aren't paused: pause them as the runbook's step 5 does, so no plan sees #{name} half-moved" unless DeployPause.paused?
  end

  # The last record! of this name into the target, from the audit log.
  def recorded
    AuditEvent.where(action: Audit::Actions::MOVE_RECORDED_BY_HAND, target_type: "Instance").where("changeset ->> 'to' = ?", target_key).order(:id)
              .select { Instance.find_by(id: _1.target_id)&.name == name }.last
  end

  # An applied access change recording the access file as main has it after the hand pull request (or its reversal).
  def access_change!(actor, state, merge_sha, back: false)
    ChangeRequest.create!(root: Tenants::Roots::NETWORK, kind: "access", state: "applied", merge_sha: merge_sha.presence, merged_at: Time.current,
                          title: "#{name}'s access #{back ? 'back as before its move by hand' : 'after its move by hand'} (CONSOLE-MOVE-RUNBOOK)",
                          files: [ { "access" => { "name" => name, "state" => state } } ], **ChangeRequest.requested_by(actor))
  end

  def instance!
    @instance ||= Instance.current.find_by(tenant: source, name:) or raise Refused, "No instance #{name} in #{Tenants::Roots.label(source)}: refresh first"
  end

  # Its services file as main has it, moved unchanged (Runs::ProposeJob#source_services).
  def services(repo)
    path = Generated::ServicesFile.path_for(source, name)
    file = repo.join(path)
    text = file.file? && !file.symlink? ? file.read : nil
    raise Refused, "#{path} isn't on main as the console wrote it" unless Generated::Header.state(text) == :intact

    text
  end
end
