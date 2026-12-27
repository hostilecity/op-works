# An instance's database backup policy (P5-POLICIES, FR-5.1, ADR 0018; mockup instance-backups.html): pg_dump on a
# schedule, pgBackRest, or none. It has no table of its own: the policy is the backup_agent service's inputs in the
# instance's services file, so applying one is a services change (ServicesRequest), checked by Ansible before approval
# and applied by it after the merge. Every other service in the file is kept as main has it, and so is any
# backup_agent input this form doesn't own.
class BackupPolicy
  include ActiveModel::Model

  METHODS = %w[pg_dump pgbackrest none].freeze
  INTERVALS = %w[daily weekly monthly].freeze
  # The backup_agent inputs this form sets; any other is carried over as main has it (review R156-3).
  OWNED = %w[method databases interval at zone keep_full restore_tables].freeze
  LABELS = { "method" => "Method", "databases" => "Databases", "interval" => "Every", "at" => "At", "zone" => "Time zone", "keep_full" => "Full backups kept", "restore_tables" => "Tables to count" }.freeze
  # Rails' Solid Queue, Cache and Cable databases: rebuilt or disposable, so left out unless chosen (FR-5.1).
  SOLID = /_(?:queue|cache|cable)\z/
  DEFAULT_AT = "02:00".freeze

  attr_reader :instance, :backup_method, :databases, :interval, :at, :zone, :keep_full, :restore_tables

  validate :allowed
  validate :backup_method_known, if: -> { errors.none? }
  validate :bucket_set_up, if: -> { errors.none? }
  validate :databases_named, if: -> { errors.none? }
  validate :services_change, if: -> { errors.none? }

  # params: as typed (backup_method, databases, interval, at, zone, keep_full); nil shows what main has. services_request: the
  # page's, when it has read the instance's services already.
  def initialize(instance:, params: nil, services_request: ServicesRequest.new(instance:))
    @instance = instance
    @services_request = services_request
    values = params ? params.to_h.transform_keys(&:to_s) : from_main
    @backup_method = values["backup_method"].to_s
    @databases = values["databases"].to_s
    @interval = values["interval"].presence || "daily"
    @at = values["at"].presence || DEFAULT_AT
    @zone = values["zone"].presence
    @keep_full = values["keep_full"].to_s
    @restore_tables = values["restore_tables"].to_s
  end

  def current = @services_request.current

  # Why there can be no policy here, or nil: the instance needs postgres on main, and its services must be changeable.
  # Once a submit has checked again under the lock, its answer is the one shown (review R156-1).
  def refusal
    (@request || @services_request).refusal || ("Backups need the PostgreSQL service on #{instance.name}: install it on the Services tab first." unless current.key?("postgres"))
  end

  def pending_change = (@request || @services_request).pending_change

  # Whether main has the backup_agent service, and its inputs when they are a mapping (review R156-5).
  def applied? = current.key?("backup_agent")

  def applied = current["backup_agent"].is_a?(Hash) ? current["backup_agent"] : nil

  def bucket = Integration.for("backup_bucket")

  # The app's own databases, as the postgres service names them, without Solid Queue, Cache and Cable's.
  def default_databases = Array(current.dig("postgres", "app_databases")).grep_v(SOLID)

  def submit!(actor:)
    return nil unless valid?

    change = @request.submit!(actor:, title: "Backups on #{instance.name} in #{instance.tenant_label}: #{summary}")
    @request.errors.each { errors.add(:base, label(_1.message)) } unless change
    change
  end

  # Whether this method can't be chosen: on the console's own instance, one that would restart its database.
  def method_blocked?(method)
    services = method == "none" ? {} : { "backup_agent" => { "method" => method } }
    ServicesRequest.console_refusal(instance.tenant, instance.name, services).present?
  end

  def summary = self.class.describe("method" => backup_method, "interval" => interval, "at" => at, "zone" => zone)

  # A policy's inputs in words, for the card and the pull request's title.
  def self.describe(inputs)
    case inputs["method"]
    when "pg_dump" then "pg_dump #{inputs['interval']} at #{BackupSchedule.new(inputs).named}"
    when "pgbackrest" then "pgBackRest, full on Sundays at #{BackupSchedule.new(inputs).named}"
    when "none" then "none"
    else "backup_agent with method #{inputs['method'].inspect}, which the console doesn't know"
    end
  end

  private

  def from_main
    inputs = applied || {}
    { "backup_method" => inputs["method"] || "none", "databases" => Array(inputs["databases"].presence || default_databases).join(", "),
      "interval" => inputs["interval"], "at" => inputs["at"], "zone" => (inputs["zone"] || TimeZones::UTC if applied), "keep_full" => inputs["keep_full"], "restore_tables" => Array(inputs["restore_tables"]).join(", ") }
  end

  def allowed
    reason = refusal
    errors.add(:base, reason) if reason
  end

  def backup_method_known
    errors.add(:backup_method, "must be pg_dump, pgBackRest or none") unless METHODS.include?(backup_method)
  end

  # The role's first check would fail the Ansible check without the bucket's settings (review R156-2).
  def bucket_set_up
    errors.add(:base, "Set up the Backup bucket in Settings, Integrations first.") unless backup_method == "none" || bucket.set_up?
  end

  def databases_named
    errors.add(:databases, "can't be empty: name at least one") if backup_method != "none" && database_list.empty?
  end

  def database_list = databases.split(/[\s,]+/).reject(&:empty?).uniq

  # The services main has, with backup_agent's inputs replaced (or removed for none), checked as any services change.
  def services_change
    services = current.deep_dup
    if backup_method == "none"
      services.delete("backup_agent")
    else
      services["backup_agent"] = inputs
    end
    @request = ServicesRequest.new(instance:, services:)
    @request.errors.each { errors.add(:base, label(_1.message)) } unless @request.valid?
  end

  def inputs
    found = (applied || {}).except(*OWNED).merge("method" => backup_method, "databases" => database_list, "at" => at.strip, **BackupSchedule.zone_input(zone))
    found["interval"] = interval if backup_method == "pg_dump"
    tables = restore_tables.split(/[\s,]+/).reject(&:empty?).uniq
    found["restore_tables"] = tables if tables.any?
    found["keep_full"] = keep_full.match?(/\A\d{1,4}\z/) ? keep_full.to_i : keep_full.strip if backup_method == "pgbackrest" && keep_full.strip.present?
    found
  end

  # The catalog's words name inputs by key ("backup_agent.at isn't a valid time"); the form names them by label.
  def label(message)
    message.sub(/\ABackup_agent\.(\w+) isn't a valid \w+/i) { "#{LABELS.fetch(::Regexp.last_match(1), ::Regexp.last_match(1))} isn't valid" }
  end
end
