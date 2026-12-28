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
        Tunnel.new(instance:, routes: Array(row.services[ServiceCatalog::TUNNEL].to_h["routes"]).map { |route| renaming.key?(route["vm"]) ? route.merge("vm" => renaming[route["vm"]]) : route }, read: reads[key])
      end
    end
  end

  # The names its own record has, as the instances are called now.
  def names_on(tunnel) = (@names_on ||= {})[tunnel] ||= Maintenance.current_names(tunnel.found, instance_names)

  # What each of those sends there (Maintenance.current_answers).
  def answers_on(tunnel) = (@answers_on ||= {})[tunnel] ||= Maintenance.current_answers(tunnel.found, instance_names)

  # The console's copy for a name: one that is on goes before one that isn't.
  def copy(name) = copies[name]&.max_by { [ _1.on? ? 1 : 0, _1.changed_at.to_f ] }

  # The latest switch of a name on a tunnel, or nil.
  def switch(name, tunnel) = switches[[ name, tunnel.instance.tenant, tunnel.instance.name ]]

  # { new name => old } of the renames that main has and the console's records don't yet (INSTANCE-RENAME): a plan meanwhile
  # reads main's routes, which have the new name already.
  def renaming = @renaming ||= ChangeRequest.where(kind: "rename", rename_step: nil).where.not(merge_sha: nil).where.not(state: %w[applied superseded]).order(:id).select(&:name_changes?).to_h { [ _1.instance_name, _1.renamed_from ] }

  # The latest switch of each name on a tunnel's instance; every run of them there; and whether any run turns a name on.
  def switches_on(instance) = switches.select { |(_, tenant, name), _| [ tenant, name ] == [ instance.tenant, instance.name ] }.values

  def runs_on(instance) = switch_runs.select { [ _1.root, _1.tunnel ] == [ instance.tenant, instance.name ] }.map(&:id)

  def turning_on?(name) = switch_runs.any? { _1.app == name && _1.turn == "on" && %w[queued running].include?(_1.state) }

  # What is at work on the tunnel's instance, which a queued switch waits for: "change", "reboot" or nil.
  def busy(tunnel)
    return "change" if work.writer_on(tunnel.instance)

    "reboot" if work.reboot_on(tunnel.instance)
  end

  private

  def copies = @copies ||= Maintenance.includes(:instance).group_by { _1.instance.name }

  def instance_names = @instance_names ||= InstanceNames.new

  # A switch's run, with the instance and the tunnel's as they are called now.
  SwitchRun = Data.define(:id, :root, :tunnel, :app, :turn, :state)

  # Oldest first. Not those on a tunnel that was removed since.
  def switch_runs
    @switch_runs ||= Run.where(job_type: "maintenance").where("NOT coalesce(maintenance, '{}') ? 'gone'").order(:id).pluck(:id, :root, :parameters, :state, :created_at).map do |id, root, given, state, at|
      SwitchRun.new(id:, root:, tunnel: instance_names.now(root, given["instance"], since: at), app: instance_names.current(given["app"], since: at), turn: given["turn"], state:)
    end
  end

  # The latest of each name on each tunnel.
  def switches
    @switches ||= begin
      latest = switch_runs.to_h { [ [ _1.app, _1.root, _1.tunnel ], _1.id ] }
      runs = Run.where(id: latest.values).index_by(&:id)
      latest.transform_values { MaintenanceSwitch.new(runs.fetch(_1), instance_names) }
    end
  end

  def work = @work ||= RebootBoard.new
end
