# The Instances list (NEW-LOOK, FR-1.2; mockup instances-v3.html): a row per instance with its one status, the most pressing
# of its own changes and signals, in the words of Tenants and the bell (RowStatus). Read for all of them at once, from what
# the console has recorded: the number of queries doesn't grow with the instances.
class InstancesList
  Row = Data.define(:signals, :status) do
    delegate :instance, :stopped?, to: :signals

    def running? = instance.power_state == "on"

    # Under its status in a list, with "off" or "suspended" for one that is that too where the status doesn't say so (owner,
    # 2026-12-26), one no longer in git among them. Not of one never read or not created, which claims nothing.
    def line
      power = instance.power_state if instance.in_state && instance.observed_at && instance.power_state.in?(%w[off suspended])
      power = nil if power == "suspended" && instance.in_git && !(status.target == :changes || status.target.is_a?(ChangeRequest)) # one of what is wrong, which is said or counted
      said = status.kind.in?(%i[off idle]) || status.label == "Rebooting" || status.detail.to_s.split("; ").last == power
      power && !said ? [ status.line, power ].compact.join("; ") : status.line
    end
  end

  # rows: each instance's, with its signals (InstancesHelper#instance_rows).
  def initialize(rows) = @signals = rows

  def rows = (@rows ||= @signals.map { Row.new(signals: _1, status: status(_1)) })

  # The changes that go on, by the instance they are about, newest first.
  def self.changes_under_way = by_instance(ChangePage.for(ChangePage.in_group("in_progress").order(id: :desc).to_a))

  # A change is an instance's when it is about the one of that name in a tenant it is about. One being renamed has either name.
  def self.by_instance(pages)
    pages.each_with_object({}) { |page, all| page.tenants.product([ page.change.instance_name, page.change.renamed_from ].compact.uniq).each { |key| (all[key] ||= []) << page } }
  end

  private

  def status(row)
    stopped, waiting = [ stopped_changes, waiting_changes ].map { _1[[ row.instance.tenant, row.instance.name ]] }
    return RowStatus.stopped(stopped, all: :changes) if stopped

    troubled(row, :fail, :bad) || (RowStatus.waiting(waiting, all: :changes) if waiting) || under_way(row) || troubled(row, :warn, :warn) || unread(row) || held(row) || calm(row)
  end

  # What is wrong, then what more of it, whether it is off too, and how much else is wrong.
  def troubled(row, level, kind)
    words, signal = row.trouble(level)
    return unless words

    RowStatus.new(kind:, label: words, detail: [ signal&.more, ("off" if row.stopped?) ].compact.join("; ").presence, others: row.troubles.size - 1, target: ([ row.instance, signal ] if signal))
  end

  def under_way(row)
    return RowStatus.new(kind: :run, label: row.state.last) if %w[Rebooting Stopping Starting].include?(row.state.last)

    change = applying(row).reject(&:held?).first or return
    return RowStatus.new(kind: :run, label: "Being created", target: change.change) if change.change.kind == "request"

    RowStatus.new(kind: :run, label: "Change under way", detail: change.title.doing, target: change.change)
  end

  # A change that goes on once it is on, in its page's words.
  def held(row)
    change = applying(row).find(&:held?) or return
    RowStatus.new(kind: :held, label: change.status.last, detail: [ change.headline, ("off" if row.stopped?) ].compact.join("; "), target: change.change)
  end

  def applying(row) = changes_under_way.fetch([ row.instance.tenant, row.instance.name ], [])

  def unread(row) = (at = row.instance.observed_at)&.before?(TenantsList::STALE_AFTER.ago) ? RowStatus.unread(at) : nil

  def calm(row)
    return RowStatus.new(kind: :idle, label: "Not read yet") unless row.instance.observed_at

    row.stopped? ? RowStatus.new(kind: :off, label: "Off") : RowStatus.new(kind: :ok, label: "Healthy")
  end

  def stopped_changes = (@stopped_changes ||= self.class.by_instance(ChangePage.needing_attention))

  def waiting_changes = (@waiting_changes ||= self.class.by_instance(ChangeRequest.waiting.order(:id).map { ChangePage.new(_1) }))

  def changes_under_way = (@changes_under_way ||= self.class.changes_under_way)
end
