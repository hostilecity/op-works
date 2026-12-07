# An instance's database backup policy (P5-POLICIES, FR-5.1, ADR 0018; mockup instance-backups.html): pg_dump on a
# schedule, pgBackRest, or none. It has no table of its own: the policy is the backup_agent service's inputs in the
# instance's services file, so applying one is a services change (ServicesRequest), checked by Ansible before approval
# and applied by it after the merge. Every other service in the file is kept as main has it.
class BackupPolicy
  include ActiveModel::Model

  METHODS = %w[pg_dump pgbackrest none].freeze
  INTERVALS = %w[daily weekly monthly].freeze
  # Rails' Solid Queue, Cache and Cable databases: rebuilt or disposable, so left out unless chosen (FR-5.1).
  SOLID = /_(?:queue|cache|cable)\z/
  DEFAULT_AT = "02:00".freeze

  attr_reader :instance, :backup_method, :databases, :interval, :at, :keep_full

  validate :allowed
  validate :backup_method_known, if: -> { errors.none? }
  validate :services_change, if: -> { errors.none? }

  # params: as typed (backup_method, databases, interval, at, keep_full); nil shows what main has.
  def initialize(instance:, params: nil)
    @instance = instance
    @services_request = ServicesRequest.new(instance:)
    values = params ? params.to_h.transform_keys(&:to_s) : from_main
    @backup_method = values["backup_method"].to_s
    @databases = values["databases"].to_s
    @interval = values["interval"].presence || "daily"
    @at = values["at"].presence || DEFAULT_AT
    @keep_full = values["keep_full"].to_s
  end

  def current = @services_request.current

  # Why there can be no policy here, or nil: the instance needs postgres on main, and its services must be changeable.
  def refusal = @services_request.refusal || ("Backups need the PostgreSQL service on #{instance.name}: add it under Change services first." unless current.key?("postgres"))

  def pending_change = @services_request.pending_change

  # The policy main has, for the card: nil when there is none.
  def applied = current["backup_agent"]

  def bucket = Integration.for("backup_bucket")

  # The app's own databases, as the postgres service names them, without Solid Queue, Cache and Cable's.
  def default_databases = Array(current.dig("postgres", "app_databases")).grep_v(SOLID)

  def submit!(actor:)
    return nil unless valid?

    @request.submit!(actor:, title: "Backups on #{instance.name} (#{instance.project}): #{summary}")
  end

  def summary
    case backup_method
    when "pg_dump" then "pg_dump #{interval} at #{at} UTC"
    when "pgbackrest" then "pgBackRest, full on Sundays at #{at} UTC"
    else "none"
    end
  end

  private

  def from_main
    inputs = applied || {}
    { "backup_method" => inputs["method"] || "none", "databases" => Array(inputs["databases"].presence || default_databases).join(", "),
      "interval" => inputs["interval"], "at" => inputs["at"], "keep_full" => inputs["keep_full"] }
  end

  def allowed
    reason = refusal
    errors.add(:base, reason) if reason
  end

  def backup_method_known
    errors.add(:backup_method, "must be pg_dump, pgBackRest or none") unless METHODS.include?(backup_method)
  end

  # The services main has, with backup_agent's inputs replaced (or removed for none), checked as any services change.
  def services_change
    services = current.deep_dup
    if backup_method == "none"
      services.delete("backup_agent")
    else
      services["backup_agent"] = inputs
    end
    @request = ServicesRequest.new(instance:, services:)
    @request.errors.each { errors.add(:base, _1.message) } unless @request.valid?
  end

  def inputs
    found = { "method" => backup_method, "databases" => databases.split(/[\s,]+/).reject(&:empty?), "at" => at.strip }
    found["interval"] = interval if backup_method == "pg_dump"
    found["keep_full"] = keep_full.match?(/\A\d{1,4}\z/) ? keep_full.to_i : keep_full.strip if backup_method == "pgbackrest" && keep_full.strip.present?
    found
  end
end
