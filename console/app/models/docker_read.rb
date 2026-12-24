# What the latest docker_read found on one instance with Docker (SERVICE-TABS-DOCKER, FR-4.2): one row per instance.
#
# running: Docker answered. down: the instance did, Docker isn't running. unreachable and failed keep what the last read
# that got through found (found, found_at), which the tab shows as older.
class DockerRead < ApplicationRecord
  STATES = %w[running down unreachable failed].freeze
  STALE_AFTER = 2.hours

  belongs_to :run, optional: true

  validates :state, inclusion: { in: STATES }
  validates :tenant, :name, presence: true

  STATES.each { |state| define_method(:"#{state}?") { self.state == state } }

  # A size as Docker says it, in thousands: "4.1 GB", "438 MB".
  def self.size(bytes)
    return format("%.1f GB", bytes / 1e9) if bytes.to_i >= 1e9

    bytes.to_i < 1e6 ? "#{(bytes.to_i / 1e3).ceil} kB" : "#{(bytes / 1e6).round} MB"
  end

  def self.for(instance) = find_by(tenant: instance.tenant, name: instance.name)

  def self.record!(tenant:, name:, run:, state:, found: nil, now: Time.current)
    transaction do
      row = lock.find_or_initialize_by(tenant:, name:)
      row.assign_attributes(run:, state:, read_at: now)
      row.assign_attributes(found:, found_at: now) if found
      row.save!
      row
    end
  end

  # One container, as the read found it.
  Container = Data.define(:name, :kind, :tier, :state, :health, :since, :restarts, :image, :newer, :ports, :starts_itself, :long_lived, :looks_up_names, :replaced) do
    def self.from(row) = new(**members.index_with { row[_1.to_s] }, since: Time.zone.parse(row["since"].to_s))

    def running? = state == "running" || restarting? || state == "paused"

    # Docker's restart would start any other: an old release's, say, beside the new one.
    def restartable? = %w[running restarting].include?(state)

    def restarting? = state == "restarting"

    def rollback? = kind == "app" && !running?

    # What the page says is wrong with it, or nil.
    def trouble
      return :restarting if restarting?
      return :unhealthy if running? && health == "unhealthy"

      :names if looks_up_names == false
    end
  end

  def containers = @containers ||= Array(found["containers"]).map { Container.from(_1) }

  def container(name) = containers.find { _1.name == name }

  # What Restart all restarts, and what stops with Docker and doesn't come back.
  def restarted = containers.select { _1.running? && _1.long_lived }

  def left_stopped = containers.select { _1.running? && !_1.long_lived && !_1.starts_itself }

  # { "Images" => bytes, … }, as Docker counts them.
  def disk = found["disk"].to_h

  def unused = Array(found["unused"])

  def unused_count = found["unused_count"].to_i

  def freed = found["freed"].to_i

  def version = found["version"]
end
