# The Tunnel tab's figures for one instance with Cloudflare Tunnel (CLOUDFLARE-TUNNEL-SERVICE, FR-6.8): one row per
# instance. What the latest tunnel_read found on it (vm, replaced by each read), the request counters of the last reads
# (samples, for the last hour's figures), and each route's DNS record as its tenant root's last plan found it (dns,
# recorded by that plan: Runs::PlanJob).
#
# online: cloudflared runs with every connection it expects registered. degraded: it runs with fewer. offline: it isn't
# running, or has none. unreachable: the read couldn't reach the instance. failed: the read failed otherwise. The last
# two keep what the read before them found (vm), which the tab shows as older.
class TunnelRead < ApplicationRecord
  STATES = %w[online degraded offline unreachable failed].freeze
  # How often the worker reads each tunnel (config/recurring.yml); a read older than STALE_AFTER is shown as such.
  EVERY = 5.minutes
  STALE_AFTER = 15.minutes
  # cloudflared registers four connections to Cloudflare's edge unless told otherwise.
  CONNECTIONS = 4
  # The request counters kept, a little over the hour the tab shows.
  KEPT = 70.minutes
  WINDOW = 1.hour
  DNS_STATES = %w[in_place pending drifted differs].freeze

  belongs_to :run, optional: true
  belongs_to :dns_run, class_name: "Run", optional: true

  validates :state, inclusion: { in: STATES }, allow_nil: true
  validates :tenant, :name, presence: true

  def self.for(instance) = find_by(tenant: instance.tenant, name: instance.name)

  # Saves a read of the instance over the one before it. vm: nil keeps the previous read's (an unreachable or failed read).
  def self.record!(tenant:, name:, run:, state:, vm: nil, now: Time.current)
    transaction do
      row = lock.find_or_initialize_by(tenant:, name:)
      row.assign_attributes(run:, state:, read_at: now)
      if vm
        row.vm = row.vm.to_h.slice("live").merge(vm) # one with no record yet, as after a rebuild, says nothing of its routes
        row.samples = (row.samples.select { Time.zone.parse(_1.first.to_s)&.>=(now - KEPT) } + [ [ now.utc.iso8601, vm["requests"], vm["errors"] ] ]).last(50)
      end
      row.save!
      row
    end
  end

  # Each tunnel's records as a plan of tenant's root found them ({ instance => { hostname => state } }): every row of the
  # tenant gets its own, none for an instance whose tunnel file the plan didn't have.
  # except: the names it must leave alone (ChangeRequest.renames_unsettled).
  def self.record_dns!(tenant:, records:, run:, now: Time.current, except: [])
    transaction do
      ((records.keys | where(tenant:).pluck(:name)) - except).each do |name|
        row = lock.find_or_initialize_by(tenant:, name:)
        row.update!(dns: records.fetch(name, {}).select { |_, state| DNS_STATES.include?(state) }, dns_run: run, dns_read_at: now)
      end
    end
  end

  # The routes that were served there when it was last read, with their instances' names as they are now, or nil when that isn't known.
  # "unchecked": of an instance in maintenance, whose app nobody has looked at yet.
  def live(names = InstanceNames.new)
    found = vm.to_h["live"] or return

    found["routes"].map { |route| { **route, "vm" => Maintenance.current_names({ "names" => [ route["vm"] ], "renamed" => found["renamed"] }, names).first, **({ "unchecked" => true } if found["unchecked"].include?(route["hostname"])).to_h } }
  end

  # The same as far as it can be told now: not once services were applied there after it.
  def live_now(names = InstanceNames.new)
    live(names) unless vm.to_h["live"].nil? || Run.where(job_type: %w[service_apply service_install], root: tenant).exists?([ "finished_at > ?", vm["live"]["at"] ])
  end

  STATES.each { |state| define_method(:"#{state}?") { self.state == state } }

  def read? = read_at.present?

  def stale?(now: Time.current) = read? && read_at < now - STALE_AFTER

  # Requests and origin errors over the last hour: the counters now less the oldest kept within the hour (one no higher,
  # so not from before a restart). With no earlier read in the hour, since cloudflared started (since_start). nil
  # without a read that had them.
  def last_hour(now: Time.current)
    latest = samples.last
    return nil unless latest && latest[1].is_a?(Numeric)

    base = samples.find { |at, requests, _| (time = Time.zone.parse(at.to_s)) && time >= now - WINDOW && requests.is_a?(Numeric) && requests <= latest[1] }
    since_start = base.nil? || base.equal?(latest)
    base = [ nil, 0, 0 ] if since_start
    { requests: latest[1] - base[1], errors: latest[2].to_i - base[2].to_i, since_start: }
  end
end
