# The audit log page (FR-S.4, P1-AUDIT; mockup audit.html), adapted from Fleet Security. Built from query parameters so every
# view can be bookmarked: actor_type (operator or system), actor (part of an operator's email), action, target (part of
# the target's name as recorded), from and to (whole days of zone, the reader's, both included), and one keyset cursor, before or after.
#
# Read-only: this only ever reads AuditEvent. Pages are keyset ranges on (occurred_at, id), newest first (Keyset).
class AuditLog
  PER_PAGE = 50
  PARAMS = %i[actor_type actor action target from to before after].freeze
  ACTOR_TYPES = { "operator" => "Operators", "system" => "System" }.freeze
  MAX_TEXT = 254 # the longest email
  DATE_FORMAT = /\A\d{4}-\d{2}-\d{2}\z/

  attr_reader :actor_type, :actor, :action, :target, :from, :to, :errors

  def initialize(params = {}, zone: Current.zone)
    @zone = zone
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
    @keyset = Keyset.new(scope, column: :occurred_at, per_page: PER_PAGE, before: params[:before], after: params[:after])
  end

  def valid? = errors.empty?

  def filtered? = filter_params.any?

  # The date as typed, for redisplay when it is invalid.
  def raw(field) = field == :from ? @raw_from : @raw_to

  # The filters, without blanks, for links that keep them (pages).
  def filter_params = { actor_type:, actor:, action:, target:, from: @raw_from, to: @raw_to }.compact

  delegate :invalid_cursor?, to: :@keyset

  def page = valid? ? @keyset.page : Keyset::Page.new(records: [], newer: nil, older: nil)

  # Every matching event, in no particular order.
  def scope
    scope = filter_actor(AuditEvent.all)
    scope = scope.where(action:) if action
    scope = scope.where("audit_events.target_label ILIKE ?", like(target)) if target
    scope = scope.where(occurred_at: from.in_time_zone(@zone)..) if from
    scope = scope.where(occurred_at: ...(to + 1).in_time_zone(@zone)) if to
    scope
  end

  private

  # The email filter matches the email the operator had when it happened (actor_label), as the Who column shows it.
  def filter_actor(scope)
    return scope.where(actor_type: "system") if actor_type == "system"

    scope = scope.where(actor_type: "operator") if actor_type == "operator" || actor
    actor ? scope.where("audit_events.actor_label ILIKE ?", like(actor)) : scope
  end

  def like(text) = "%#{ActiveRecord::Base.sanitize_sql_like(text)}%"

  # A NUL byte can't reach PostgreSQL (review R70-5): it is dropped, like surrounding space.
  def text(value) = value.to_s.delete("\0").squish.first(MAX_TEXT).presence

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
