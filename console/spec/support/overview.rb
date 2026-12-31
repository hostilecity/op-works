# The Overview mockups' sample tenants (overview-v2.html), as records: who is where, and the rules on main between them.
module OverviewHelpers
  SAMPLE = {
    "shop" => [ "public", %w[web-1 web-2 db-1 cache-1 worker-1] ], "analytics" => [ "public", %w[stats-1 stats-db] ], "media" => [ "public", [] ],
    "payments" => [ "protected", %w[ledger-1 ledger-db queue-1] ], "build" => [ "protected", [ "runner-1", "runner-2", "cache-2", *("runner-3".."runner-9"), "registry" ] ],
    "identity" => [ "private", %w[auth-1 auth-db] ]
  }.freeze

  def sample_network!
    SAMPLE.each { |name, (posture, vms)| overview_tenant!(name, posture:).then { vms.each { |vm| overview_vm!(vm, name) } } }
    overview_vm!("lb", "legacy/platform", network: "protected")
    overview_vm!("proxy-1", "legacy/platform", network: "protected")
    inbound!("payments", "ledger-db", "5432", [ "tenant", "shop" ])
    inbound!("identity", "auth-1", "443", [ "tenant", "payments" ])
    inbound!("shop", "web-1", "443", [ "tenant", "identity" ])
    inbound!("analytics", "stats-1", "443", [ "tenant", "build" ], [ "internet", nil ])
    inbound!("build", "runner-1", "22", [ "instance", "lb" ])
  end

  def overview_tenant!(name, posture: "public") = new_tenant!(name, posture:, root_written: true, interface_identifier: "opt#{Tenant.networked.count + 1}")

  # An instance with nothing wrong and nothing unchecked. disk: how full, in percent; nil for never measured.
  def overview_vm!(name, tenant, network: "tenant", power_state: "on", services: {}, disk: 40, **attributes)
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state:, num_cpus: 2, memory_mb: 4096, disk_gb: 40, network:, dns_name: "#{name}.example.net", observed_at: Time.current, **attributes).tap do
      InstanceService.create!(tenant:, name:, state: services.any? ? "generated" : "none", services:, commit_sha: "a" * 40, synced_at: Time.current)
      SizeSample.create!(tenant:, name:, kind: "filesystem", subject: "/", bytes: 40.gigabytes * disk / 100, capacity: 40.gigabytes, taken_at: Time.current) if disk
    end
  end

  # What the Overview says needs the owner (OVERVIEW-STRIP), first to last: [title, what more it says, the link's words, where it goes].
  def needs_you_things(page)
    page.css("#needs_you .bar, #needs_you .row").map do |thing|
      link = thing.name == "a" ? thing : thing.at_css("a")
      [ thing.at_css("strong").text, thing.at_css("small")&.text, (thing.at_css(".act") || link).text, link["href"] ]
    end
  end

  # A tenant's rules on main: one for each source, all to one instance's port.
  def inbound!(tenant, vm, ports, *sources, protocol: "TCP")
    rules = sources.each_with_index.map do |(from, source), i|
      { "id" => format("r%06d", i), "from" => from, "source" => source, "targets" => [ { "id" => format("t%06d", i), "vm" => vm, "port" => "app" } ] }
        .merge(from == "internet" ? { "targets" => [ { "id" => "t0000ff", "vm" => vm, "port" => "app", "wan_port" => 8443 } ] } : {})
        .merge(from == "instance" ? { "source_host" => "#{source}.example.net", "source_network" => "protected" } : {}).compact
    end
    tenant_file!(tenant, { "vms" => { vm => { "host" => "#{vm}.example.net", "ports" => { "app" => { "ports" => Array(ports), "protocol" => protocol } } } }, "rules" => rules })
  end
end

RSpec.configure { _1.include OverviewHelpers }
