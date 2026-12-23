# Tunnels, their routes, what each showed of itself and the switches made on them (INSTANCE-MAINTENANCE), as the worker leaves
# them. web-1 is an app's instance, and tunnel-1 runs a tunnel in another tenant.
RSpec.shared_context "maintenance records" do
  def instance!(name, tenant: "app", **attributes)
    Instance.create!({ tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, power_state: "on", dns_name: "#{name}.example.net", os: "Debian 13",
                       network: "tenant", disk_count: 1, observed_at: Time.current }.merge(attributes))
  end

  # routes!(tunnel, "app.example.net" => "web-1")
  def routes!(instance, routes)
    row = InstanceService.find_or_initialize_by(tenant: instance.tenant, name: instance.name)
    services = row.services.to_h.merge("cloudflare_tunnel" => { "tunnel_name" => instance.name, "routes" => routes.map { |hostname, vm| { "hostname" => hostname, "vm" => vm, "port" => 443, "scheme" => "https" } } })
    row.update!(state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)
  end

  # What a read found on a tunnel. holds: what doesn't, as page: false.
  def found!(instance, names, at: Time.current, file: "there", **holds)
    maintenance = { "file" => file, "names" => names, "at" => at.utc.iso8601(6), "matches" => true, "loaded" => true, "ready" => true, "page" => names.any? }.merge(holds.stringify_keys)
    row = TunnelRead.find_or_initialize_by(tenant: instance.tenant, name: instance.name)
    row.update!(state: "online", read_at: at, vm: { "connections" => 4, "requests" => 10, "errors" => 0, "maintenance" => maintenance })
  end

  # The console's copy: on these tunnels.
  def copy!(instance, *tunnels, on: true, by: "jane@example.com", at: 5.minutes.ago)
    Maintenance.create!(instance:, on:, tunnels: tunnels.map(&:id), changed_by_label: by, changed_at: at)
  end

  # On, as a switch and the read after it leave it.
  def on!(instance = web, *tunnels, **)
    tunnels = [ tunnel ] if tunnels.empty?
    copy!(instance, *tunnels, **)
    tunnels.each { found!(_1, [ instance.name ]) }
  end

  # A maintenance run as the worker leaves it.
  def switch!(turn, on: tunnel, app: "web-1", state: "failed", press: "press-1", at: 1.minute.ago, reason: "not_switched", by: operator, **facts)
    Run.create!(job_type: "maintenance", root: on.tenant, state:, parameters: { "tenant" => on.tenant, "instance" => on.name, "app" => app, "turn" => turn }, failure_reason: (reason if state == "failed"),
                created_at: at, started_at: (at unless state == "queued"), finished_at: (at if %w[failed succeeded].include?(state)), queued_job_id: SecureRandom.uuid, heartbeat_at: at,
                maintenance: { "press" => press, "began" => (true unless state == "queued"), **facts.stringify_keys }.compact, **Run.starter_columns(by))
  end

  def status(name = "web-1") = MaintenanceBoard.new.status(name)

  def switches = Run.where(job_type: "maintenance").order(:id)
end

RSpec.shared_context "a tunnel with maintenance" do
  include_context "maintenance records"

  let!(:app_tenant) { new_tenant!("app", posture: "public", root_written: true, interface_identifier: "opt8") }
  let!(:edge_tenant) { new_tenant!("edge", root_written: true, interface_identifier: "opt9") }
  let!(:web) { instance!("web-1") }
  let!(:tunnel) { instance!("tunnel-1", tenant: "edge") }
end
