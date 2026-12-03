# The audit log page (FR-S.4, P1-AUDIT; mockup audit.html), adapted from fleet-cmdb. Built from query parameters so every
# view can be bookmarked: actor_type (operator or system), actor (part of an operator's email), action, target (part of
# the target's name as recorded), from and to (whole UTC days, both included), and one keyset cursor, before or after.
#
# Read-only: this only ever reads AuditEvent. Pages are keyset ranges on (occurred_at, id), newest first, so a page costs
# the same however long the log grows; there are no page numbers or total count.
class AuditLog
  PER_PAGE = 50
  PARAMS = %i[actor_type actor action target from to before after].freeze
  ACTOR_TYPES = { "operator" => "Operators", "system" => "System" }.freeze
  MAX_TEXT = 254 # the longest email
  DATE_FORMAT = /\A\d{4}-\d{2}-\d{2}\z/
  # Readable: the event's occurred_at in UTC to the microsecond, a comma, and its id.
  CURSOR_FORMAT = /\A(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?Z),([1-9]\d{0,17})\z/
  KEY = "(audit_events.occurred_at, audit_events.id)".freeze
  NEWEST_FIRST = [ Arel.sql("audit_events.occurred_at DESC"), Arel.sql("audit_events.id DESC") ].freeze
  OLDEST_FIRST = [ Arel.sql("audit_events.occurred_at ASC"), Arel.sql("audit_events.id ASC") ].freeze

  Cursor = Data.define(:occurred_at, :id) do
    # A Cursor, or nil when value is not one (malformed, an impossible time, or out of range).
    def self.parse(value)
      match = CURSOR_FORMAT.match(value.to_s) or return nil
      time = Time.iso8601(match[1])
      # Time.iso8601 rolls 30 February over to 2 March; a cursor this page wrote always reads back the same.
      return nil unless time.strftime("%Y-%m-%dT%H:%M:%S") == match[1][0, 19]

      new(occurred_at: time, id: Integer(match[2], 10))
    rescue ArgumentError
      nil
    end

    def self.of(event) = new(occurred_at: event.occurred_at, id: event.id)

    def to_param = "#{occurred_at.utc.strftime('%Y-%m-%dT%H:%M:%S.%6N')}Z,#{id}"
  end

  # events: newest first. newer and older: the cursor parameters for the neighbouring pages, or nil.
  Page = Data.define(:events, :newer, :older)

  attr_reader :actor_type, :actor, :action, :target, :from, :to, :errors

  def initialize(params = {})
    @actor_type = ACTOR_TYPES.key?(params[:actor_type]) ? params[:actor_type] : nil
    @actor = text(params[:actor]) unless @actor_type == "system" # the system has no email to match
    @action = Audit::Actions::ALL.include?(params[:action]) ? params[:action] : nil
    @target = text(params[:target])
    @errors = {}
    @raw_from = params[:from].to_s.strip.presence
    @raw_to = params[:to].to_s.strip.presence
    @from = date(:from, @raw_from)
    @to = date(:to, @raw_to)
    errors[:to] = "To is before From." if from && to && to < from
    @before = params[:before].presence
    @after = params[:after].presence
  end

  def valid? = errors.empty?

  def filtered? = filter_params.any?

  # The date as typed, for redisplay when it is invalid.
  def raw(field) = field == :from ? @raw_from : @raw_to

  # The filters, without blanks, for links that keep them (pages).
  def filter_params = { actor_type:, actor:, action:, target:, from: @raw_from, to: @raw_to }.compact

  # The cursor parameter was present but is not a valid position: malformed, tampered with, or both before and after
  # at once. The page then starts from the newest event.
  def invalid_cursor?
    return false if @before.nil? && @after.nil?

    (@before && @after) || cursor.nil?
  end

  def page
    return Page.new(events: [], newer: nil, older: nil) unless valid?

    if !invalid_cursor? && @after
      newer_page(cursor)
    else
      older_page(invalid_cursor? ? nil : cursor)
    end
  end

  # Every matching event, in no particular order.
  def scope
    scope = filter_actor(AuditEvent.all)
    scope = scope.where(action:) if action
    scope = scope.where("audit_events.target_label ILIKE ?", like(target)) if target
    scope = scope.where(occurred_at: from.beginning_of_day.utc..) if from
    scope = scope.where(occurred_at: ...(to + 1).beginning_of_day.utc) if to
    scope
  end

  private

  def cursor = (@cursor = defined?(@cursor) ? @cursor : Cursor.parse(@before || @after))

  # Events older than the cursor (or the newest), newest first.
  def older_page(position)
    rows = scope
    rows = rows.where("#{KEY} < (?, ?)", position.occurred_at, position.id) if position
    rows = rows.order(*NEWEST_FIRST).limit(PER_PAGE + 1).to_a
    events = rows.first(PER_PAGE)
    Page.new(events:, newer: position && newer_link(events, position), older: rows.size > PER_PAGE ? { before: Cursor.of(events.last).to_param } : nil)
  end

  # The way back from a page reached with a cursor: the events newer than its first, or, from a cursor past the oldest
  # event (only a hand-made link), the first page.
  def newer_link(events, position)
    if events.any?
      first = events.first
      { after: Cursor.of(first).to_param } if scope.where("#{KEY} > (?, ?)", first.occurred_at, first.id).exists?
    elsif scope.where("#{KEY} >= (?, ?)", position.occurred_at, position.id).exists?
      {}
    end
  end

  # Events newer than the cursor, newest first. When they reach the newest event this is the first page, so going back
  # always ends on a full first page.
  def newer_page(position)
    rows = scope.where("#{KEY} > (?, ?)", position.occurred_at, position.id).order(*OLDEST_FIRST).limit(PER_PAGE + 1).to_a
    return older_page(nil) if rows.size <= PER_PAGE

    events = rows.first(PER_PAGE).reverse
    Page.new(events:, newer: { after: Cursor.of(events.first).to_param }, older: { before: Cursor.of(events.last).to_param })
  end

  def filter_actor(scope)
    case actor_type
    when "system" then scope.where(actor_type: "system")
    when "operator" then actor ? scope.where(actor_type: "operator", actor_id: operators_named(actor)) : scope.where(actor_type: "operator")
    else actor ? scope.where(actor_type: "operator", actor_id: operators_named(actor)) : scope
    end
  end

  # Case-insensitive substring match on the email, as a subquery: operators are few.
  def operators_named(text) = Operator.where("operators.email ILIKE ?", like(text)).select(:id)

  def like(text) = "%#{ActiveRecord::Base.sanitize_sql_like(text)}%"

  def text(value) = value.to_s.squish.first(MAX_TEXT).presence

  def date(field, value)
    return nil if value.nil?

    # A date input cannot show a value it does not understand, so the message repeats what was given.
    shown = value.first(20)
    parsed = value.match?(DATE_FORMAT) ? Date.strptime(value, "%Y-%m-%d") : nil
    errors[field] = "“#{shown}” is not a date. Enter one as YYYY-MM-DD." unless parsed
    parsed
  rescue Date::Error
    errors[field] = "“#{shown}” is not a real date. Enter one as YYYY-MM-DD."
    nil
  end
end
