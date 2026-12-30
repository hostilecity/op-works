# What a change request knows of a move across Terraform states (TENANT-MOVE, ADR 0023 point 5): a move of a VM from
# its tenant's root (source_root) into another tenant's (root), its steps, the roots it holds, and the changes that
# follow it: its tidy change, and its revert.
#
# A move's files, in one commit:
#
#   [ { "write" => values },                                   the VM in the one shape, in the target's root
#     { "import" => { "name" => vm, "record_id" => id } },     import_<vm>.tf, the ID read from the source's state
#     { "services" => { "name" => vm, "content" => bytes } },  its services file, moved unchanged (when it has one)
#     { "delete" => source instance file }, { "delete" => source services file },
#     { "removed" => { "name" => vm } },                       removed_<vm>.tf in the source's root
#     { "access" => { "name" => vm, "state" => ... } } ]        its access file, as the target tenant's (when it has one)
#
# A tidy change deletes the import and removed files; a revert writes the source's files back ("tenant" names the root
# an instance or services file goes in) and deletes the target's, and its access file as it was.
module MoveChange
  extend ActiveSupport::Concern

  # Each step's name once done, in order (ADR 0023 point 5, "The run, in order").
  MOVE_STEPS = %w[target_applied forgotten network_applied restarted addressed dns done closed carded].freeze # the last two are a rail move's (RailMoveChange)
  # The kinds of a move and the changes that follow it, which plan more than one root.
  MOVE_KINDS = %w[move tidy revert].freeze

  included do
    belongs_to :move_change_request, class_name: "ChangeRequest", optional: true
    has_many :root_holds, dependent: nil

    validates :move_step, inclusion: { in: MOVE_STEPS }, allow_nil: true
    validates :source_root, presence: true, if: -> { MOVE_KINDS.include?(kind) }
    validate :not_held, on: :create
  end

  class_methods do
    # Pending changes on any of these roots (keys): planned first there (root), moved out of there (source_root), or a
    # change of the network project, which plans it, moves, reverts and those with rules still to apply (ChangeReach) among them. A tenant change's own root counts too.
    def open_on(keys, except: nil)
      keys = Array(keys)
      scope = pending.where(root: keys).or(pending.where(source_root: keys))
      scope = scope.or(pending.where(kind: "tenant").where("files -> 0 -> 'tenants' ->> 'tenant' IN (?) OR files -> 0 -> 'tenant_root' ->> 'tenant' IN (?)", keys, keys))
      if keys.include?(Tenants::Roots::NETWORK) # a move plans the network project too, and so does a rename whose instance has rules
        scope = scope.or(pending.where(kind: %w[move revert rail_move])).or(pending.where(kind: "rename").where("files @> ?", [ { tenant_access: {} } ].to_json)).or(opening_reach)
      end
      scope = scope.or(pending.where("change_requests.online ->> 'tenant' IN (?)", keys)) # its sign-in, or what leads to it
      scope = keys.reduce(scope) { |found, key| found.or(pending.putting_back(key)) }
      scope = scope.where.not(id: except) if except
      scope.order(:id)
    end

    # The tidy change still open for a VM's name (ADR 0023 point 5, "Tidy"): until it's applied, the name can't be
    # requested into or moved into either root, and the moved VM can't be retired or resized.
    def pending_tidy_for(name)
      pending.where(kind: "tidy").find_by("target_path LIKE ?", "%/#{sanitize_sql_like("import_#{name}.tf")}")
    end

    # Names of VMs a merged move not done yet moves out of or into this root, and both names of a merged rename whose
    # records aren't changed yet: instance and services sync leave them as they are, until step 5 moves the rows (ADR 0023
    # point 5, "Holds"), or the rename changes its own (INSTANCE-RENAME).
    def moving_names(key)
      renaming(key).flatten + where(kind: %w[move rail_move]).where.not(merge_sha: nil).where.not(state: %w[applied superseded]).where("root = :key OR source_root = :key", key:).map(&:instance_name)
    end

    # The instances a move or its revert took out of this tenant or into it after a plan began, which may have read main from before.
    def moved_since(key, since)
      where(kind: %w[move revert], updated_at: since..).where.not(merge_sha: nil).where("root = :key OR source_root = :key", key:).map(&:instance_name)
    end

    # The newest applied move of a VM's name whose tidy change was never opened or was closed unapplied, or nil: its
    # import and removed files are still on main, so the VM isn't retired or resized until it is.
    def untidy_move_of(name)
      where(kind: "move", state: "applied").where("target_path LIKE ?", "%/#{sanitize_sql_like("instance_#{name}.tf")}").order(id: :desc).first&.then { _1.tidy_due? ? _1 : nil }
    end

    # The instance's move not done yet (open, or merged and not applied), or nil.
    def pending_move_of(instance)
      pending.where(kind: "move", source_root: instance.tenant).find_by("target_path LIKE ?", "%/#{sanitize_sql_like("instance_#{instance.name}.tf")}")
    end

    # Why a change on these roots must wait for a move holding one of them (but except, the move itself), or nil.
    def hold_refusal(keys, except: nil)
      hold = RootHold.on(keys)
      return "#{hold.refusal}." if hold && hold.change_request_id != except

      nil
    end
  end

  # A merged move not done yet: it holds its three roots.
  def moving? = %w[move rail_move].include?(kind) && merged? && !applied? && !superseded?

  # The step a move takes next (1 to 5), or nil when it's done.
  def move_step_number
    return nil if move_step == "done"
    return RailMoveChange::RAIL_STEPS.fetch(move_step) if moves_rail?

    { nil => 1, "target_applied" => 2, "forgotten" => 3, "network_applied" => 4, "restarted" => 4, "addressed" => 4, "dns" => 5 }.fetch(move_step)
  end

  # Records a step done (Runs::MoveWork).
  def move_step!(step) = update_columns(move_step: step, updated_at: Time.current)

  # A move's or a revert's source and target in words.
  def source_label = Tenants::Roots.label(source_root)

  def target_label = Tenants::Roots.label(root)

  def target_tenant = Tenant.by_key(root)

  # Where it goes, as the form has it (MoveRequest).
  def move_choice = [ root, rail ].compact.join("/")

  # The rail it goes onto: of a tenant with several, the one its file names (ADR 0026).
  def target_rail = target_tenant&.rail_for(rail)

  # The move's tidy change and revert, newest first.
  def follow_ups = ChangeRequest.where(move_change_request_id: id).order(id: :desc)

  def tidy_change = follow_ups.find_by(kind: "tidy")

  def revert_change = follow_ups.find_by(kind: "revert")

  # Resume (ADR 0023 point 5, "Failure and resume"): a merged move whose run stopped, from its first step not done.
  def resume? = %w[move rail_move].include?(kind) && failed? && merged?

  # Resume, unless its revert is open: the two would put different files on main.
  def resumable? = resume? && !revert_change&.pending?

  # Revert: a failed step 1 whose target state holds nothing under module.<vm>, as the worker last found it (the
  # failed apply, or an abandon run), and no revert open or applied already.
  def revert? = kind == "move" && resume? && move_step.nil? && move_target_state == [] && !revert_change&.then { _1.pending? || _1.applied? }

  # Abandon: a failed step 1 whose target state may hold what it imported (or wasn't read), before any revert.
  def abandon? = kind == "move" && resume? && move_step.nil? && move_target_state != [] && !abandoning?

  def abandoning? = Run.where(job_type: "abandon", state: %w[queued running]).where("parameters->>'change_request' = ?", id.to_s).exists?

  def resume!(actor:)
    self.class.transaction do
      lock!
      next false unless resumable? && !abandoning?

      update!(state: "applying", failure: nil)
      run = Runs.start!(job_type: "apply", parameters: { root:, change_request: id, resume: "move" }, actor:)
      update!(apply_run: run)
      Audit.record(actor:, action: Audit::Actions::MOVE_RESUMED, target: self, changes: { "step" => move_step_number })
      true
    end
  end

  # Starts the abandon run (ADR 0001's one exception): the caller has checked a second factor and the typed name.
  def abandon!(actor:)
    self.class.transaction do
      lock!
      next nil unless abandon?

      Runs.start!(job_type: "abandon", parameters: { root:, change_request: id }, actor:)
    end
  end

  # A move done without its tidy change (proposing it failed when the move finished): the change's page offers it.
  # A move done whose import and removed files are still on main: no tidy change open or applied.
  def tidy_due? = kind == "move" && applied? && !follow_ups.where(kind: "tidy").any? { _1.pending? || _1.applied? }

  # Why an unmerged move can't be approved now, or nil: MoveRequest's refusals, checked again (ADR 0023 point 5).
  def move_refusal
    return nil unless kind == "move" && !merged? && waiting_for_approval?

    instance = Instance.current.find_by(tenant: source_root, name: instance_name) or return "#{instance_name} is no longer in #{source_label}."
    form = MoveRequest.new(instance:, target: root, change: self)
    form.refusal || form.target_refusal
  end

  # Proposes the revert: the source's files and the access file back as they were, the target's deleted. Returns it.
  def revert!(actor:)
    self.class.transaction do
      lock!
      next nil unless revert?

      ChangeRequest.propose!(root:, source_root:, kind: "revert", move_change_request: self, actor:, files: revert_files,
                             title: "Revert move ##{id}: #{instance_name} back in #{source_label}", audit: { "move" => id })
    end
  end

  # After step 5: the import and removed files go (owner, 2026-12-13: approved without a second factor).
  def propose_tidy!(actor:)
    ChangeRequest.propose!(root:, source_root:, kind: "tidy", move_change_request: self, actor:, audit: { "move" => id },
                           title: "Tidy move ##{id}: #{instance_name}'s import and removed files",
                           files: [ { "delete" => Generated::MoveFiles::ImportFile.path_for(root, instance_name) },
                                    { "delete" => Generated::MoveFiles::RemovedFile.path_for(source_root, instance_name) } ])
  end

  # The import addresses, with the IDs the merged file names.
  def import_ids
    values = files.find { _1.key?("import") }&.fetch("import") or return {}

    Generated::MoveFiles::ImportFile.new(tenant: root, name: values.fetch("name"), record_id: values["record_id"]).ids
  end

  # Whether the move had a services file, and an access file, to carry.
  def moves_services? = files.any? { _1.key?("services") }

  def moves_access? = files.any? { _1.key?("access") }

  private

  def revert_files
    name = instance_name
    restore = move_restore.to_h
    services = files.find { _1.key?("services") }
    [ { "write" => restore.fetch("source"), "tenant" => source_root },
      ({ "services" => { "name" => name, "content" => services.dig("services", "content"), "tenant" => source_root } } if services),
      { "delete" => Generated::MoveFiles::RemovedFile.path_for(source_root, name) },
      { "delete" => Generated::Writer.path_for(root, name) },
      ({ "delete" => Generated::ServicesFile.path_for(root, name) } if services),
      { "delete" => Generated::MoveFiles::ImportFile.path_for(root, name) },
      ({ "access" => { "name" => name, "state" => restore["access"] } } if moves_access?) ].compact
  end

  # No change is proposed on a root a move holds (ADR 0023 point 5, "Holds"), but the move's own revert.
  def not_held
    return unless kind.present? && root.present?

    keys = roots.compact
    reason = self.class.hold_refusal(keys, except: move_change_request_id)
    errors.add(:root, reason) if reason
  end
end
