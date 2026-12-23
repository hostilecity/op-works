# An instance with Docker on main, and what its last read found (SERVICE-TABS-DOCKER).
module DockerTabHelper
  def docker_instance!(name = "web-1", services: { "docker" => {} }, tenant: "legacy/fleet")
    StoredCatalog.latest || StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    InstanceService.create!(tenant:, name:, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", num_cpus: 2, memory_mb: 4096, disk_gb: 40, disk_count: 1,
                     dns_name: "#{name}.example.net", observed_at: Time.current)
  end

  def docker_access!(actor: Audit::SYSTEM)
    key = "-----BEGIN OPENSSH PRIVATE KEY-----\n#{'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW' * 3}\n-----END OPENSSH PRIVATE KEY-----"
    infrastructure_app!("hostilecity/op-works", actor:)
    Integration.transaction do
      Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: key, actor:)
      Integration.for("vsphere").change!(settings: { server: "esxi.lan", user: "svc-console" }, secret: "vsphere-#{'p' * 20}", actor:)
    end
  end

  def docker_container(name, **found)
    { "name" => name, "kind" => "app", "tier" => 1, "state" => "running", "health" => nil, "since" => 2.days.ago.utc.iso8601, "restarts" => 0, "image" => "ghcr.io/example/shop:4f1c2a9", "newer" => nil,
      "ports" => [], "starts_itself" => true, "long_lived" => true, "looks_up_names" => true }.merge(found.stringify_keys)
  end

  def docker_found(containers: nil, **found)
    containers ||= [ docker_container("postgres", kind: "postgres", health: "healthy", image: "postgres:17"), docker_container("shop-web-4f1c2a9", health: "healthy"), docker_container("shop-job-4f1c2a9"),
                     docker_container("kamal-proxy", kind: "proxy", image: "basecamp/kamal-proxy:v0.9.0", newer: true, looks_up_names: false, ports: [ { "port" => 80, "local" => false }, { "port" => 443, "local" => false } ]),
                     docker_container("shop-web-9b0e771", state: "exited", looks_up_names: nil) ]
    { "version" => "28.5.1", "containers" => containers, "disk" => { "images" => 6_800_000_000, "cache" => 2_300_000_000, "volumes" => 1_900_000_000, "containers" => 200_000_000 }, "freed" => 4_100_000_000,
      "unused" => [ { "name" => "ghcr.io/example/shop:1c77d02", "bytes" => 1_100_000_000 }, { "name" => "ghcr.io/example/shop:e04a3b9", "bytes" => 1_100_000_000 }, { "name" => "postgres:17, older", "bytes" => 438_000_000 } ],
      "unused_count" => 9 }.merge(found.stringify_keys)
  end

  def docker_read!(name = "web-1", state: "running", tenant: "legacy/fleet", **found) = DockerRead.record!(tenant:, name:, run: nil, state:, found: (docker_found(**found) if state == "running"))
end

RSpec.configure { |config| config.include DockerTabHelper }
