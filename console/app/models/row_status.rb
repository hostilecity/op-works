# A row's one status, on Tenants and Instances (TENANTS-LIST-V2, NEW-LOOK, FR-S.6), so both say the same thing in the same
# words. kind: :bad, :wait, :warn, :run, :held, :ok, :idle or :off (ListsHelper#list_status). label: what it is; detail: whose, or
# more of it. target: where it is acted on, when that isn't the row's own page: a change, an instance with its signal, or
# what the row's own helper knows.
# others: how many more things of it need a look.
RowStatus = Data.define(:kind, :label, :detail, :target, :others) do
  # Changes that didn't finish, and those to approve (ChangePage). all: where several are.
  def self.stopped(pages, all: nil) = new(kind: :bad, label: pages.one? ? "Change didn't finish" : "#{pages.size} changes didn't finish", detail: first_of(pages.map { _1.title.now }), target: pages.one? ? pages.first.change : all)

  def self.waiting(pages, all: nil) = new(kind: :wait, label: pages.one? ? "Approve a change" : "Approve #{pages.size} changes", detail: first_of(pages.map { _1.title.now }), target: pages.one? ? pages.first.change : all)

  # Plans that read an instance hourly haven't for this long, so nothing else is known to be so now.
  def self.unread(since, detail: nil) = new(kind: :warn, label: "Last read #{((Time.current - since) / 1.day).floor} days ago", detail:)

  def self.first_of(all) = all.many? ? "#{all.first} and #{all.size - 1} more" : all.first

  def initialize(detail: nil, target: nil, others: 0, **rest) = super

  # Under the label in a list.
  def line = [ detail, ("#{others} more" if others.positive?) ].compact.join("; ").presence

  # What Needs attention shows.
  def needs_you? = %i[bad wait warn].include?(kind)

  # The most pressing first.
  def rank = %i[bad wait warn run held idle off ok].index(kind)
end
