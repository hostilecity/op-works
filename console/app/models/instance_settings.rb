# Where an instance's Settings actions stand (SETTINGS-TAB; mockups settings-tab*.html): its latest Resize, Rebuild, Move
# and Retire, each under way, failed or neither, so that the tab shows one status line and the other actions wait. Read
# from their changes (a rebuild's from RebuildRequest#status, whose backup and later runs count too). Read-only.
class InstanceSettings
  ACTIONS = %i[resize rebuild move retire].freeze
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

  # Resize's, Move's or Retire's status, or nil when it is neither under way nor failed.
  def status(action)
    @statuses ||= {}
    return @statuses[action] if @statuses.key?(action)

    change = latest(action)
    state = change && STATES[change.state]
    @statuses[action] = state && Status.new(action:, state:, change:)
  end

  # The action under way, which the others wait for, or nil.
  def under_way
    return @under_way if defined?(@under_way)

    @under_way = if @rebuild.under_way? then :rebuild
    else (ACTIONS - [ :rebuild ]).find { status(_1)&.under_way? }
    end
  end

  private

  # Only this VM's: since the request that created it, never an earlier VM's of the same name. A system disk's Grow
  # (Disks) is a resize too, but not this card's.
  def latest(action)
    return nil unless instance.instance_file

    since = (@since ||= [ ChangeRequest.creating_request(instance)&.id.to_i ]).first
    changes = ChangeRequest.where(kind: action.to_s).where("id > ?", since).order(:id)
    return changes.where(source_root: instance.tenant).where("target_path LIKE ?", "%/#{ChangeRequest.sanitize_sql_like("instance_#{instance.name}.tf")}").last if action == :move

    changes = changes.where(target_path: instance.instance_file)
    action == :resize ? changes.where.not("title LIKE ?", "#{ResizeRequest::GROW_TITLE} %").last : changes.last
  end
end
