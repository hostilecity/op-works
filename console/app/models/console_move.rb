# The console's own VM, moved into a tenant by hand (CONSOLE-MOVE-RUNBOOK, ADR 0023 point 5): the worker that would run
# the move runs on it, so the owner runs the same steps from a laptop with tf-config/bin/tf, following
# docs/runbooks/move-console-to-tenant.md. This does the two parts that only the console can do, from a shell on it:
#
# - write_files!: the move's files, written into a checkout by the console's own generator (MoveRequest#files, rendered
#   by ChangeRequest#file_operations and written by Generated::Writer), exactly as a move's propose run writes them, so
#   nothing is typed by hand. MoveRequest's refusals all apply, but the console's own.
# - record!: once its card is on the target's port group and the source forgot it, its records move to the target, as a
#   move's step 5 does (Instance.move_records!), audited, and its tidy change is proposed, as after a move's run: its
#   propose run waits for the worker.
#
# Only for config/console.yml console_vm: every other VM moves from its Settings tab.
class ConsoleMove
  class Refused < StandardError; end

  attr_reader :name, :source, :target_key

  # name: the VM's, which must be console_vm's. target: the new tenant's key.
  def initialize(name:, target:)
    vm = Rails.configuration.x.console[:console_vm].to_h.transform_keys(&:to_s)
    raise Refused, "#{name} isn't the console's own VM (console_vm is #{vm['name']}): every other VM moves from its Settings tab" unless vm["name"] == name.to_s

    @name, @source, @target_key = name.to_s, vm["tenant"], target.to_s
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

  # Moves its records to the target, once the target's state holds it and the source's doesn't, and proposes the tidy
  # change, all or none. Returns the tidy change.
  def record!(actor: Audit::SYSTEM)
    tenant = Tenant.current.networked.find_by(key: target_key)
    raise Refused, "#{target_key} isn't a ready new tenant" unless tenant&.ready?
    raise Refused, "#{name} is already in tenant #{tenant.name}'s records" if Instance.current.exists?(tenant: tenant.key, name:)

    vm = instance!
    ChangeRequest.transaction do
      Instance.move_records!(name:, from: source, to: tenant.key)
      Audit.record(actor:, action: Audit::Actions::MOVE_RECORDED_BY_HAND, target: vm.reload, changes: { "from" => source, "to" => tenant.key })
      ChangeRequest.propose!(root: tenant.key, source_root: source, kind: "tidy", actor:, title: "Tidy the console's move by hand: #{name}'s import and removed files",
                             files: [ { "delete" => Generated::MoveFiles::ImportFile.path_for(tenant.key, name) },
                                      { "delete" => Generated::MoveFiles::RemovedFile.path_for(source, name) } ])
    end
  end

  private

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
