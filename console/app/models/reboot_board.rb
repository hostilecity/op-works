# What may stop a reboot now, read once for every instance on a page (RebootRequest, INSTANCE-REBOOT): the runs and moves
# at work. before: a reboot's own run, on the worker: only the runs started before it took its place count, so it never
# refuses itself because of work queued behind it. An apply that had its turn (Runs::RootTurn) always counts: none has it
# while a reboot is there first.
class RebootBoard
  # Runs that write on an instance, as a refusal names each.
  WRITERS = { "service_apply" => "services change", "service_install" => "services change", "services_restart" => "services restart", "runner_restart" => "runner restart", "docker_prune" => "image clean-up",
              "volumes" => "volume setup", "system_disk" => "disk grow", "old_copy" => "removal of an old copy", "postgres_maintenance" => "PostgreSQL maintenance", "postgres_upgrade" => "PostgreSQL update" }.freeze
  COPIES = { "backup_now" => "backup", "restore" => "restore", "restore_test" => "restore test" }.freeze
  # Checks and reads, which a reboot waits for on the instance's ansible key.
  READS = %w[service_check service_propose size_check backup_check postgres_read runner_read tunnel_read docker_read].freeze

  def initialize(before: nil) = @before = before

  # The change whose apply is past its wait on the root, or whose move holds it; or nil.
  def change_on(root)
    applying = runs.find { _1.running? && _1.turn_roots&.include?(root) }
    (applying && change_of(applying)) || holds.find { _1.key == root }&.change_request
  end

  def writer_on(instance) = on(instance, WRITERS)

  def copy_on(instance) = on(instance, COPIES)

  # A switch of maintenance on the tunnel it runs (INSTANCE-MAINTENANCE).
  def switch_on(instance) = on(instance, { "maintenance" => nil })

  # Its reboot, stop or start, or Check again.
  def reboot_on(instance) = on(instance, Reboot::JOBS.index_with(nil))

  # What a stop that ends a change waits for: a run that writes on the instance, copies its data or switches its maintenance,
  # or an apply that has its turn on the root. Not one that is parked, which writes nothing and may wait for this stop.
  def busy_on(instance, change:)
    types = WRITERS.keys + COPIES.keys + [ "maintenance" ]
    runs.find do |run|
      next if run.parked? || run.parameters["change_request"] == change

      run.running? && (run.turn_roots&.include?(instance.tenant) || (types.include?(run.job_type) && place(run) == [ instance.tenant, instance.name ]))
    end
  end

  # What such a run is, in a sentence.
  def self.work(run)
    return "change ##{run.parameters['change_request']}" if run.turn_roots

    "the #{WRITERS.merge(COPIES)[run.job_type] || 'maintenance switch'}"
  end

  # The check or read a queued reboot waits for.
  def read_before(run) = run.queued? ? runs.find { _1.id < run.id && READS.include?(_1.job_type) && place(_1) == [ run.root, run.parameters["instance"] ] } : nil

  def vsphere? = defined?(@vsphere) ? @vsphere : (@vsphere = Integration.for("vsphere").set_up?)

  # Whether a retire of the instance's file was merged, whatever came of it.
  def retired?(instance) = (@retired ||= ChangeRequest.where(kind: "retire").where.not(merge_sha: nil).distinct.pluck(:target_path).to_set).include?(instance.instance_file)

  def change_of(run) = changes[run.parameters["change_request"]]

  private

  def on(instance, types) = runs.find { types.key?(_1.job_type) && place(_1) == [ instance.tenant, instance.name ] }

  # A services change's and a first install's runs name their change, not the instance.
  def place(run) = [ run.root, run.parameters["instance"] || change_of(run)&.instance_name ]

  def runs
    @runs ||= begin
      live = Run.where(state: %w[queued running])
      mine = live.where(job_type: [ *WRITERS.keys, *COPIES.keys, *READS, *Reboot::JOBS, "maintenance" ])
      mine = mine.where(id: ...@before.id) if @before
      mine.or(live.where.not(turn_roots: nil)).order(:id).to_a
    end
  end

  def changes = @changes ||= ChangeRequest.where(id: runs.filter_map { _1.parameters["change_request"] }).index_by(&:id)

  def holds = @holds ||= RootHold.includes(:change_request).order(:id).to_a
end
