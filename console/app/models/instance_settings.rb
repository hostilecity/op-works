# Where an instance's Settings actions stand (SETTINGS-TAB; mockups settings-tab*.html): its latest Rename, Resize, Rebuild,
# Move and Retire, each under way, failed or neither, so that the tab shows one status line and the other actions wait. Read
# from their changes (a rebuild's from RebuildRequest#status, whose backup and later runs count too). Read-only.
class InstanceSettings
  ACTIONS = %i[rename resize rebuild move rail_move retire].freeze
  UNDER_WAY = %i[proposing waiting applying].freeze

  # action's latest change: state proposing, waiting (for approval), applying or failed.
  Status = Data.define(:action, :state, :change) do
    def under_way? = UNDER_WAY.include?(state)

    def failed? = state == :failed

    # Failed with its change not merged, so nothing was applied.
    def unchanged? = failed? && !change.merged?
  end

  STATES = { "proposing" => :proposing, "waiting_for_approval" => :waiting, "applying" => :applying, "failed" => :failed }.freeze

  attr_reader :instance

  def initialize(instance:, rebuild: RebuildRequest.new(instance:))
    @instance = instance
    @rebuild = rebuild
  end

  # Rename's, Resize's, Move's or Retire's status, or the system disk's Grow's (:grow, the Disks tab's); nil when it is
  # neither under way nor failed.
  def status(action)
    @statuses ||= {}
    return @statuses[action] if @statuses.key?(action)

    @statuses[action] = standing(action, latest(action))
  end

  # Where a change of action stands, as status says it: the Disks tab's volume changes too (InstanceDisks).
  def standing(action, change)
    state = if change.nil? || change.dismissed? then nil # one that failed, and was read
    elsif removed_unseen?(change) then :applying
    elsif change.rename_left? then :failed # applied, with something of it left
    else STATES[change.state]
    end
    state && Status.new(action:, state:, change:)
  end

  # Every change since this VM got its name: none of an earlier VM's of the same name.
  def changes = path ? ChangeRequest.where("id > ?", since) : ChangeRequest.none

  # The action under way, which the others wait for, or nil.
  def under_way
    return @under_way if defined?(@under_way)

    @under_way = if @rebuild.under_way? then :rebuild
    else (ACTIONS - [ :rebuild ]).find { status(_1)&.under_way? }
    end
  end

  # The merged retire that explains why main has no file of the console's for it, or nil: under way or failed
  # (status). Without it, the instance would read as managed by hand. Not once it is applied and a plan has looked since:
  # it may be an earlier instance's of the same name.
  def removal
    return @removal if defined?(@removal)

    change = latest(:retire)
    @removal = (change if change&.merged? && status(:retire))
  end

  # The change that failed after its merge and may have left the instance off or gone: where it goes on, whatever else
  # stops an action meanwhile. nil while the instance runs.
  def left_off
    return nil if instance.running?

    change = ChangeRequest.pending_for(instance) || ChangeRequest.pending_move_of(instance)
    change if change&.failed?
  end

  private

  # The path its file has, or had until a retire took it off main; nil for an instance declared by hand without one.
  def path = instance.address == "module.#{instance.name}" ? Generated::Writer.path_for(instance.tenant, instance.name) : nil

  # An applied retire whose instance no plan has looked for since: it is listed until one does.
  def removed_unseen?(change)
    change.kind == "retire" && change.applied? && change.merged? && (instance.observed_at.nil? || instance.observed_at <= change.merged_at)
  end

  # The change this VM's own come after: the request that created it, or an applied retire of an earlier VM of its name,
  # which is itself read (removed_unseen?). Or the rename that gave it the name, itself read too: what came before it under
  # that name is another's, or its own from before (INSTANCE-RENAME).
  def since
    return @since if defined?(@since)

    merged = ChangeRequest.merged_newest_first.where(target_path: path)
    last = merged.first
    return @since = last.id - 1 if last&.kind == "retire" && last.applied?

    named = merged.where(kind: %w[request rename]).find { _1.kind == "request" || _1.name_changes? }
    @since = named&.kind == "rename" ? named.id - 1 : named&.id.to_i
  end

  # Only this VM's, never an earlier VM's of the same name. A system disk's Grow (:grow) is a resize too, but not the
  # Size card's.
  def latest(action)
    return nil unless path

    changes = self.changes.where(kind: action == :grow ? "resize" : action.to_s).order(:id)
    return changes.where(source_root: instance.tenant).where("target_path LIKE ?", "%/#{ChangeRequest.sanitize_sql_like("instance_#{instance.name}.tf")}").last if action == :move

    # Under the name it had until its records have the new one.
    return changes.where(root: instance.tenant).where("target_path = ? OR (renamed_from = ? AND rename_step IS NULL)", path, instance.name).last if action == :rename

    changes = changes.where(target_path: path)
    grows = [ "title LIKE ?", "#{ResizeRequest::GROW_TITLE} %" ]
    case action
    when :grow then changes.where(grows).last
    when :resize then changes.where.not(grows).last
    else changes.last
    end
  end
end
