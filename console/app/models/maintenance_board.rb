# Everything the pages say of maintenance (INSTANCE-MAINTENANCE), read once for every instance on a page: the tunnels and
# their routes on main, what each tunnel's last read found, the console's copy, and the latest switches.
class MaintenanceBoard
  # read: its TunnelRead, or nil. found: what the last one that got through said of maintenance.
  Tunnel = Data.define(:instance, :routes, :read) do
    def found = read&.vm.to_h["maintenance"].to_h

    def found_at = found["at"]&.then { Time.iso8601(_1) }

    # Whether nothing newer than at is known, as a later read didn't get through, or it is too long ago.
    def old?(at) = at < TunnelRead::STALE_AFTER.ago || ((read&.unreachable? || read&.failed?) && read.read_at > at)

    # The hostnames it sends to an instance.
    def hostnames(name) = routes.select { _1["vm"] == name }.map { _1["hostname"] }.sort
  end

  def status(name) = (@statuses ||= {})[name] ||= MaintenanceStatus.new(name, self)

  # The names that may have something to say, for a page of many.
  def names = @names ||= (tunnels.flat_map { |tunnel| [ *tunnel.routes.map { _1["vm"] }, *names_on(tunnel) ] } + copies.keys).to_set

  def tunnels
    @tunnels ||= begin
      services = InstanceService.where("jsonb_exists(services, ?)", ServiceCatalog::TUNNEL).order(:tenant, :name).to_a
      instances = Instance.current.where(name: services.map(&:name)).index_by { [ _1.tenant, _1.name ] }
      reads = TunnelRead.where(name: services.map(&:name)).index_by { [ _1.tenant, _1.name ] }
      services.filter_map do |row|
        key = [ row.tenant, row.name ]
        instance = instances[key] or next
        Tunnel.new(instance:, routes: Array(row.services[ServiceCatalog::TUNNEL].to_h["routes"]), read: reads[key])
      end
    end
  end

  # The names its own record has, as the instances are called now.
  def names_on(tunnel) = Maintenance.current_names(tunnel.found["names"])

  # The console's copy for a name: one that is on goes before one that isn't.
  def copy(name) = copies[name]&.max_by { [ _1.on? ? 1 : 0, _1.changed_at.to_f ] }

  # The latest switch of a name on a tunnel, or nil.
  def switch(name, tunnel) = switches[[ name, tunnel.instance.tenant, tunnel.instance.name ]]

  # What is at work on the tunnel's instance, which a queued switch waits for: "change", "reboot" or nil.
  def busy(tunnel)
    return "change" if work.writer_on(tunnel.instance)

    "reboot" if work.reboot_on(tunnel.instance)
  end

  private

  def copies = @copies ||= Maintenance.includes(:instance).group_by { _1.instance.name }

  def switches
    @switches ||= Run.where(job_type: "maintenance").where("NOT coalesce(maintenance, '{}') ? 'gone'").select("DISTINCT ON (root, parameters->>'instance', parameters->>'app') runs.*")
                     .order(Arel.sql("root, parameters->>'instance', parameters->>'app', id DESC")).to_h { |run| [ [ run.parameters["app"], run.root, run.parameters["instance"] ], MaintenanceSwitch.new(run) ] }
  end

  def work = @work ||= RebootBoard.new
end
