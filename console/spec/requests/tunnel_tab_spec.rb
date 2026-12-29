require "rails_helper"

# Cloudflare Tunnel's screens (CLOUDFLARE-TUNNEL-SERVICE, FR-6.8; mockups services-v3-tunnel*.html): its marketplace
# card and Install dialog with the outbound its tenant needs, the Tunnel tab (the read's age and tiles, Routes with each
# record's DNS state, the journal redacted, the Tunnel card, Recent runs and About), Refresh, and the route dialogs, each
# opening a change. Drawn on a tenant of its own, as the mockups.
RSpec.describe "Tunnel tab", :signed_in, type: :request do
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:account) { "fedcba9876543210fedcba9876543210" }
  let!(:tenant) { new_tenant!("apps", posture: "protected", state: "ready", root_written: true) }
  let!(:vm) do
    Instance.create!(tenant: "apps", name: "cloudflared", address: "module.cloudflared", in_git: true, in_state: true, power_state: "on", family: "debian13",
                     dns_name: "cloudflared-vm.hostilecity.net", num_cpus: 1, memory_mb: 1024, disk_gb: 20)
  end
  let(:now) { Time.zone.parse("2026-12-17 14:05:00 UTC") }
  let(:routes) do
    [ { "hostname" => "shadetree.hostilecity.net", "vm" => "prod-shadetree", "port" => 443, "scheme" => "https" },
      { "hostname" => "stg-shadetree.hostilecity.net", "vm" => "stg-shadetree", "port" => 443, "scheme" => "https" },
      { "hostname" => "fleet.hostilecity.net", "vm" => "fleet-api", "port" => 443, "scheme" => "https" } ]
  end
  let(:vm_read) do
    { "active_state" => "active", "sub_state" => "running", "load_state" => "loaded", "active_since" => "2026-12-11T09:00:00Z", "ready" => true, "connections" => 4,
      "requests" => 118_200, "errors" => 355, "locations" => %w[ewr08 iad03], "version" => "2026.11.1", "tunnel_id" => "6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10", "protocol" => "quic",
      "journal" => [ { "time" => "13:52:10", "level" => "INF", "text" => "Registered tunnel connection connIndex=0 location=ewr08 protocol=quic" },
                     { "time" => "13:52:10", "level" => "INF", "text" => "Registered tunnel connection connIndex=1 location=iad03 protocol=quic" },
                     { "time" => "13:52:11", "level" => "INF", "text" => "Registered tunnel connection connIndex=2 location=ewr08 protocol=quic" },
                     { "time" => "13:52:11", "level" => "INF", "text" => "Registered tunnel connection connIndex=3 location=iad03 protocol=quic" },
                     { "time" => "13:58:40", "level" => "ERR", "text" => "Origin timed out path=/hooks?key=[redacted] originService=https://fleet-api-vm.hostilecity.net" },
                     { "time" => "14:01:02", "level" => "INF", "text" => "Updated to new configuration version=14" } ] }
  end

  before do
    travel_to(now)
    StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
    cloudflare_checked!("hostilecity.net", account:)
    %w[prod-shadetree stg-shadetree fleet-api console].each { Instance.create!(tenant: "apps", name: _1, address: "module.#{_1}", in_git: true, in_state: true, power_state: "on") }
  end

  def page = Nokogiri::HTML(response.body)

  def dump(name) = ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)

  def tiles = page.css("#tunnel_tiles > div").map { |tile| [ tile.at_css("dt").text, tile.at_css("dd").xpath("node()[not(self::small)]").text, tile.at_css("dd > small").text ].map(&:squish) }

  def rows = page.css("#tunnel_routes li.tn").map { |row| [ row.at_css(".who"), row.at_css(".sta"), row.at_css("[data-maintenance]"), row.at_css(".mr ul") ].compact.map { _1.text.squish } }

  def facts(selector) = page.at_css(selector).css(".kvs dt, .kvs dd").map { _1.text.squish }.each_slice(2).to_h

  def tab = ServiceCatalog::TUNNEL

  def installed!(routes: self.routes)
    InstanceService.create!(tenant: "apps", name: "cloudflared", state: "generated", services: { tab => { "tunnel_name" => "apps" }.merge(routes.any? ? { "routes" => routes } : {}) },
                            commit_sha: "a" * 40, synced_at: now)
    ChangeRequest.create!(root: "apps", title: "Install Cloudflare Tunnel on cloudflared in apps", kind: "services", state: "applied", merge_sha: "c" * 40, merged_at: Time.zone.parse("2026-12-09 10:00 UTC"),
                          files: [ { "services" => { "name" => "cloudflared", "services" => { tab => { "tunnel_name" => "apps" } } } },
                                   { "tunnel" => { "name" => "cloudflared", "tunnel_name" => "apps", "account_id" => account, "dns_zone" => "hostilecity.net", "routes" => [] } } ],
                          **ChangeRequest.requested_by(operator))
  end

  def run!(job_type, state, parameters: { "tenant" => "apps", "instance" => "cloudflared" })
    Run.create!(job_type:, parameters:, root: "apps", state:, **Run.starter_columns(Audit::SYSTEM))
  end

  def read!(state: "online", vm: vm_read, read_at: now - 2.minutes, dns: routes.to_h { [ _1["hostname"], "in_place" ] })
    TunnelRead.create!(tenant: "apps", name: "cloudflared", run: run!("tunnel_read", "succeeded"), state:, vm:, read_at:, samples: [ [ (now - 58.minutes).iso8601, 100_000, 300 ], [ read_at.iso8601, vm["requests"], vm["errors"] ] ],
                       dns:, dns_run: run!("plan", "succeeded", parameters: { "root" => "apps" }), dns_read_at: now - 30.minutes)
  end

  def integrations!
    Integration.transaction do
      Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator)
      infrastructure_app!("hostilecity/op-works", actor: operator)
    end
  end

  it "offers Cloudflare Tunnel as a card, and installs it, listing only what its tenant lacks" do
    InstanceService.create!(tenant: "apps", name: "cloudflared", state: "generated", services: {}, commit_sha: "a" * 40, synced_at: now)
    get instance_path(vm, tab: "services")
    dump("tunnel-marketplace")
    card = page.css("li.c-sv").find { _1.at_css("strong").text == "Cloudflare Tunnel" }
    expect(card.at_css(".ce").text).to eq("Networking")

    OpnsenseAlias.create!(name: "Cloudflare", alias_type: "network", seen_at: now)
    allow(ChangeRequest).to receive(:tenant_access_state).with("apps").and_return({ "egress" => [ { "alias" => "Cloudflare", "ports" => "443", "protocol" => "TCP" },
                                                                                                   { "alias" => "debian", "ports" => "80:443", "protocol" => "TCP" } ] })
    get instance_path(vm, tab: "services", install: tab)
    dump("tunnel-install")
    expect(page.at_css("#service_dialog_title").text).to eq("Install Cloudflare Tunnel on cloudflared")
    expect(page.at_css("#services_request_inputs_cloudflare_tunnel_tunnel_name")["value"]).to eq("apps")
    expect(page.at_css("[name*='[routes]']")).to be_nil
    expect(page.css("#reach li").map { _1.at_css("b").text + " " + _1.at_css(".rc-a").text }).to eq([ "Cloudflare Cloudflare 7844 tcp, udp" ])
    expect(page.at_css("#reach_rest").text).to include("In place already: Cloudflare, Debian.")

    post install_service_instance_path(vm), params: { services_request: { service: tab, inputs: { tab => { tunnel_name: "apps" } } } }
    change = ChangeRequest.order(:id).last
    expect(response).to redirect_to(change_request_path(change))
    expect(change.files.last).to eq("tunnel" => { "name" => "cloudflared", "tunnel_name" => "apps", "account_id" => account, "dns_zone" => "hostilecity.net", "install" => true, "routes" => [] })
  end

  it "shows the tab as the mockup does: tiles, routes with their DNS state and a pending one, the log redacted, the Tunnel card, Recent runs and About" do
    installed!
    read = read!
    ServiceCheck.create!(tenant: "apps", name: "cloudflared", run: run!("service_check", "succeeded"), state: "in_sync", changed_tasks: 0, checked_at: now - 25.minutes)
    pending = ChangeRequest.create!(root: "apps", title: "Route console.hostilecity.net to console:443 on cloudflared's tunnel", kind: "services", state: "waiting_for_approval",
                                    files: [ { "services" => { "name" => "cloudflared", "services" => { tab => { "tunnel_name" => "apps", "routes" => routes + [ routes.last.merge("hostname" => "console.hostilecity.net", "vm" => "console") ] } } } },
                                             { "tunnel" => { "name" => "cloudflared", "tunnel_name" => "apps", "account_id" => account, "dns_zone" => "hostilecity.net", "routes" => %w[console.hostilecity.net fleet.hostilecity.net shadetree.hostilecity.net stg-shadetree.hostilecity.net] } } ],
                                    **ChangeRequest.requested_by(operator))
    get instance_path(vm, tab:)
    dump("tunnel-tab")
    expect(page.css("nav.tabs a").map { _1.text.squish }).to eq(%w[Overview Services Tunnel Disks Settings])
    expect(page.at_css("#tunnel_asof").text.squish).to eq("Read 2 minutes ago Set up Instance access and GitHub first")
    expect(tiles).to eq([ [ "Connections", "4 of 4", "QUIC, to ewr08 and iad03" ], [ "Routes", "4", "3 in place, 1 pending" ], [ "Requests, last hour", "18.2 k", "0.3% errors at the origin" ],
                          [ "cloudflared", "2026.11.1", "up 6 days" ] ])
    expect(rows).to eq([
      [ "fleet.hostilecity.net to fleet-api · 443, HTTPS", "In place Proxied CNAME to this tunnel", "Edit Remove" ],
      [ "shadetree.hostilecity.net to prod-shadetree · 443, HTTPS", "In place Proxied CNAME to this tunnel", "Edit Remove" ],
      [ "stg-shadetree.hostilecity.net to stg-shadetree · 443, HTTPS", "In place Proxied CNAME to this tunnel", "Edit Remove" ],
      [ "console.hostilecity.net to console · 443, HTTPS", "Pending Change ##{pending.id} waits for your approval" ]
    ])
    expect(page.css("#tunnel_log pre .rd").map(&:text)).to eq([ "[redacted]" ])
    expect(page.at_css("#tunnel_log pre").text.lines.size).to eq(6)
    expect(page.at_css("#tunnel_log .ch").text.squish).to eq("Log1 error in the last 6 lines")
    expect(page.at_css("#tunnel_log details")["open"]).to be_nil
    expect(facts("#tunnel_card")).to eq("Name" => "apps", "Tunnel ID" => "6f1c2a9e-4d3b-4c1e-9a77-0e5b8d2f6a10", "DNS read by" => "plan ##{read.dns_run_id}", "Created" => "9 Dec · change ##{ChangeRequest.first.id}",
                                        "Defined in" => "tenants/apps/instance_cloudflared.tunnel.tf", "Routes from" => "The services file on main, rendered by Ansible",
                                        "DNS zone" => "hostilecity.net", "Runs as" => "cloudflared, systemd unit cloudflared.service",
                                        "Credential" => "On the instance only0600 root, given to the service by systemd; not in git, logs or Activity",
                                        "Service" => "cloudflare_tunnel, version 1", "Package" => "cloudflared 2026.11.1, from Cloudflare's apt repository, key pinned",
                                        "Ansible check" => "As they should be 17 Dec 13:40 UTC")
    expect(page.css("#tunnel_runs li").map { _1.text.squish }.first).to start_with("Route console.hostilecity.net to console:443 on cloudflared's tunnel Approve it · by")
    expect([ page.at_css("#tunnel_kept").text, page.at_css("#remove_cloudflare_tunnel") ]).to eq([ "Remove its routes first", nil ])
    expect(page.text).not_to include("VM")
  end

  it "says what it doesn't know yet: no read, a read on its way, an old one, a failed one, and records not planned, drifted or being removed" do
    installed!(routes: routes.first(2))
    get instance_path(vm, tab:)
    expect(page.at_css("#tunnel_asof").text.squish).to eq("Not read yet Set up Instance access and GitHub first")
    expect(tiles.first(3)).to eq([ [ "Connections", "Not read yet", "Read every 5 minutes" ], [ "Routes", "2", "0 in place, 2 not in place" ], [ "Requests, last hour", "—", "Not read yet" ] ])
    expect(rows.map(&:second)).to eq([ "Not read yet" ] * 2)
    expect(page.at_css("#tunnel_log").text).to include("Not read yet.")
    expect(facts("#tunnel_card")["Tunnel ID"]).to eq("Not read yet")

    TunnelRead.create!(tenant: "apps", name: "cloudflared", dns: { "shadetree.hostilecity.net" => "drifted", "stg-shadetree.hostilecity.net" => "pending" }, dns_run: run!("plan", "succeeded", parameters: { "root" => "apps" }))
    reading = run!("tunnel_read", "running")
    get instance_path(vm, tab:)
    expect(page.at_css("#tunnel_asof").text.squish).to eq("Not read yet Reading…")
    expect(page.at_css("#refresh_tunnel")["disabled"]).to eq("disabled")
    expect(rows.map(&:second)).to eq([ "Changed outside the console Open apps", "Pending Not applied yet" ])
    TunnelRead.sole.update!(dns: { "shadetree.hostilecity.net" => "differs" })
    get instance_path(vm, tab:)
    expect(rows.first.second).to eq("Not as it should be Open apps")
    expect(page.at_css("#route_shadetree-hostilecity-net .stt")["class"].split).to include("warn")
    reading.update!(state: "succeeded")

    TunnelRead.delete_all
    read!(state: "unreachable", read_at: now - 20.minutes, vm: vm_read.merge("journal" => []))
    removal = ChangeRequest.create!(root: "apps", title: "Remove route", kind: "services", state: "waiting_for_approval",
                                    files: [ { "services" => { "name" => "cloudflared", "services" => { tab => { "tunnel_name" => "apps", "routes" => routes.first(1) } } } },
                                             { "tunnel" => { "name" => "cloudflared", "tunnel_name" => "apps", "account_id" => account, "dns_zone" => "hostilecity.net", "routes" => %w[shadetree.hostilecity.net] } } ],
                                    **ChangeRequest.requested_by(operator))
    get instance_path(vm, tab:)
    expect(page.at_css("#tunnel_asof").text).to include("Read 20 minutes ago")
    expect(page.at_css("#tunnel_asof .late")).to be_present
    expect(tiles.first).to eq([ "Connections", "Unknown", "The instance couldn't be reached" ])
    expect(rows.second.second).to eq("Pending Change ##{removal.id} removes it")
    expect(page.at_css("#tunnel_log").text).to include("The journal had no lines.")
    removal.update!(state: "rejected")

    TunnelRead.update_all(state: "failed")
    get instance_path(vm, tab:)
    expect(tiles.first.last).to eq("The last read failed")
    TunnelRead.update_all(state: "offline", vm: vm_read.merge("active_state" => "failed", "connections" => 0, "requests" => 0, "errors" => 0))
    get instance_path(vm, tab:)
    expect(tiles.first).to eq([ "Connections", "0 of 4", "cloudflared is failed" ])
    TunnelRead.update_all(state: "degraded", vm: vm_read.merge("connections" => 2, "protocol" => nil, "locations" => [], "active_since" => nil, "version" => nil), samples: [ [ (now - 2.minutes).iso8601, 0, 0 ] ])
    get instance_path(vm, tab:)
    expect(tiles.values_at(0, 2, 3)).to eq([ [ "Connections", "2 of 4", "" ], [ "Requests, last hour", "0", "No requests · since cloudflared started" ], [ "cloudflared", "—", "" ] ])
    expect(page.at_css("#tunnel_card").text).to match(/Created\s*9 Dec · change #\d+/)
  end

  it "leads from a record that isn't right to Put it back, only where its tenant's page offers it and it would do it" do
    installed!(routes: routes.first(1))
    TunnelRead.create!(tenant: "apps", name: "cloudflared", dns: { "shadetree.hostilecity.net" => "differs" }, dns_run: run!("plan", "succeeded", parameters: { "root" => "apps" }))
    row = { "kind" => "unapplied", "resource" => 'module.tunnel_cloudflared.cloudflare_record.route["shadetree.hostilecity.net"]', "setting" => "Other settings", "names" => %w[content] }
    replaced = row.merge("setting" => "Whole resource", "change" => "Would be replaced")
    fix = lambda do |*drift|
      tenant.update!(drift:)
      get instance_path(vm, tab:)
      page.at_css("#route_shadetree-hostilecity-net .sta").then { [ _1.text.squish, _1.at_css("small a")["href"] ] }
    end
    offered = [ "Not as it should be Put it back on apps's page", tenant_path("apps", anchor: "drift_heading") ]
    opened = [ "Not as it should be Open apps", tenant_path("apps") ]
    expect(fix.(row)).to eq(offered)
    get tenant_path("apps")
    expect(page.at_css("#put_back").text).to eq("Put it back")
    expect(fix.(row.merge("resource" => "cloudflare_record.route_shadetree_hostilecity_net"))).to eq(offered) # one taken over
    expect(fix.(row, replaced)).to eq(opened)
    expect(fix.(row.merge("resource" => "module.tunnel_cloudflared.cloudflare_zero_trust_tunnel_cloudflared.this"))).to eq(opened) # another difference
    expect(fix.()).to eq(opened)
    TunnelRead.sole.update!(dns: { "shadetree.hostilecity.net" => "drifted" })
    expect(fix.(row.merge("kind" => "outside"))).to eq([ "Changed outside the console Put it back on apps's page", offered.last ])
    ChangeRequest.propose!(root: "apps", kind: "put_back", title: "Put apps back as it should be", files: [ { "put_back" => { "name" => nil } } ], actor: operator)
    expect(fix.(row)).to eq([ "Changed outside the console Open apps", opened.last ]) # it is on its way: the page says so
  end

  it "has no routes yet: says so, and offers Remove, which stops cloudflared and destroys the tunnel in one change" do
    installed!(routes: [])
    ChangeRequest.update_all(merged_at: nil, merge_sha: nil, state: "rejected")
    get instance_path(vm, tab:)
    expect(page.at_css("#tunnel_routes").text).to include("No routes yet.")
    expect(facts("#tunnel_card")).to include("DNS zone" => "—")
    expect(page.at_css("#tunnel_runs").text).to include("Rejected · by")
    expect(page.at_css("#remove_cloudflare_tunnel")["href"]).to eq(instance_path(vm, tab:, remove: tab))

    get instance_path(vm, tab:, remove: tab)
    dump("tunnel-remove")
    expect(page.at_css("#service_dialog").text.squish).to include("This stops cloudflared and destroys the tunnel in Cloudflare.")
    expect(page.at_css("#service_dialog button[type=submit]").text).to eq("Remove")
    post remove_service_instance_path(vm), params: { services_request: { service: tab }, ConfirmsName::PARAM => "cloudflared" }
    change = ChangeRequest.order(:id).last
    expect(response).to redirect_to(change_request_path(change))
    expect(change.files.last).to eq("delete" => "tf-config/tenants/apps/instance_cloudflared.tunnel.tf")
    get instance_path(vm, tab: "services")
    expect(page.text).not_to include("Recent runs")
    ChangeRequest.delete_all
    InstanceService.delete_all
    get instance_path(vm, tab: "services")
    expect(page.css("nav.tabs a").map { _1.text.squish }).to eq(%w[Overview Services Disks Settings])
  end

  it "reads the tunnel again on Refresh, once, with instance access and GitHub and the tunnel on main" do
    post refresh_tunnel_instance_path(vm)
    expect(flash[:alert]).to eq("Set up Instance access and GitHub in Settings, Integrations first.")
    integrations!
    post refresh_tunnel_instance_path(vm)
    expect(flash[:alert]).to eq("cloudflared has no Cloudflare Tunnel.")
    installed!
    post refresh_tunnel_instance_path(vm)
    expect(response).to redirect_to(instance_path(vm, tab:))
    expect(Run.where(job_type: "tunnel_read").sole).to have_attributes(parameters: { "tenant" => "apps", "instance" => "cloudflared" }, started_by_type: "operator")
    expect { post refresh_tunnel_instance_path(vm) }.not_to change(Run, :count)
    get instance_path(vm, tab:)
    expect(page.at_css("#refresh_tunnel")).to satisfy { [ _1.text, _1.key?("disabled") ] == [ "Reading…", true ] }
  end

  # TUNNEL-ROUTE-TAKEOVER.
  it "gives Add route the hostnames that are on another tunnel, and Remove where a record taken over pointed" do
    installed!
    target = "11111111-2222-3333-4444-555555555555.cfargotunnel.com"
    integration = Integration.for("cloudflare")
    zones = integration.check_results.map { _1["zone"] ? _1.merge("zone" => _1["zone"].merge("tunneled" => { "app.hostilecity.net" => target, "fleet.hostilecity.net" => target })) : _1 }
    integration.update_columns(check_results: zones)
    get instance_path(vm, tab:, route: "add")
    expect(JSON.parse(page.at_css("[data-controller=route-takeover]")["data-route-takeover-elsewhere-value"])).to eq("app.hostilecity.net" => target) # its own route is left out
    expect(page.at_css("#route_elsewhere")).to have_attributes(text: "Points to another tunnel today. This change moves it here.").and(satisfy { _1.key?("hidden") })
    expect(page.at_css("#service_dialog").text).to include("A hostname on another tunnel moves here. One with any other DNS record is refused.")
    dump("takeover-add")

    get instance_path(vm, tab:, route: "remove", hostname: "fleet.hostilecity.net")
    expect(page.at_css("#route_pointed_to")).to be_nil
    ChangeRequest.last.then { |change| change.update!(files: [ change.files.first, { "tunnel" => change.files.last["tunnel"].merge("routes" => [ "fleet.hostilecity.net" ], "takeovers" => { "fleet.hostilecity.net" => { "record" => "#{'a' * 32}/#{'b' * 32}", "from" => target } }) } ]) }
    get instance_path(vm, tab:, route: "remove", hostname: "fleet.hostilecity.net")
    expect(page.at_css("#route_pointed_to").text.squish).to eq("To send it back instead, first set its target in Cloudflare to #{target}. Its record is then left as it is.")
    dump("takeover-remove")
  end

  it "offers every zone the token can edit, names those the tunnel has, and says what stays of a route in one it can't (TUNNEL-ZONES)" do
    installed!
    cloudflare_checked!("example.org", "hostilecity.net", account:)
    get instance_path(vm, tab:, route: "add")
    expect(page.css("#tunnel_route_zone option").map(&:text)).to eq([ "hostilecity.net", "example.org" ])
    expect(facts("#tunnel_card")).to include("DNS zone" => "hostilecity.net")
    post tunnel_route_instance_path(vm), params: { tunnel_route: { operation: "add", hostname: "app", zone: "example.org", vm: "console", port: "443", scheme: "https" } }
    change = ChangeRequest.order(:id).last
    expect(change.files.last["tunnel"]["zones"].keys).to eq([ "app.example.org" ])
    change.update_columns(state: "applied", merge_sha: "d" * 40, merged_at: now)
    InstanceService.last.update!(services: change.files.first.dig("services", "services"))
    get instance_path(vm, tab:)
    expect(facts("#tunnel_card")).to include("DNS zones" => "hostilecity.net, example.org")
    get instance_path(vm, tab:, route: "remove", hostname: "app.example.org")
    expect(page.at_css("#service_dialog").text).to include("Its DNS record is deleted, so the hostname stops working.")
    cloudflare_checked!("hostilecity.net", account:)
    get instance_path(vm, tab:, route: "remove", hostname: "app.example.org")
    expect(page.at_css("#route_lost_zone").text).to eq("The hostname stops working. Its DNS record stays, as the Cloudflare token can't edit example.org.")
    get instance_path(vm, tab:, route: "remove", hostname: "fleet.hostilecity.net")
    expect(page.at_css("#service_dialog .svc-callout").text).to eq("The Cloudflare token can't edit example.org any more, so nothing else can be removed while app.example.org is a route. Give the token that zone, or remove that route first.")
    expect(page.at_css("#service_dialog").text).not_to include("Its DNS record is deleted")
    expect(page.at_css("#service_dialog button[type=submit]")).to be_key("disabled")
    dump("zones-held-remove")
    get instance_path(vm, tab:, route: "edit", hostname: "app.example.org")
    expect(page.at_css("#service_dialog button[type=submit]")).not_to be_key("disabled")
  end

  it "shows a route whose takeover stopped, and lets Remove take its place, from the tab and from the change's page" do
    installed!
    host = "app.hostilecity.net"
    record = { "record" => "#{'a' * 32}/#{'b' * 32}", "from" => "11111111-2222-3333-4444-555555555555.cfargotunnel.com" }
    values = ChangeRequest.last.files.last["tunnel"].merge("routes" => [ *routes.map { _1["hostname"] }, host ], "takeovers" => { host => record }, "taking" => [ host ])
    services = { tab => { "tunnel_name" => "apps", "routes" => [ *routes, routes.last.merge("hostname" => host) ] } }
    change = ChangeRequest.create!(root: "apps", title: "Route #{host}", kind: "services", state: "failed", failure: "It stopped", pr_number: 42, merge_sha: "d" * 40, merged_at: now + 1.minute, approved_at: now,
                                   files: [ { "services" => { "name" => "cloudflared", "services" => services } }, { "tunnel" => values } ], **ChangeRequest.requested_by(operator))
    remove = instance_path(vm, tab:, route: "remove", hostname: host)
    get change_request_path(change)
    expect(page.at_css("#remove_stopped_route")).to have_attributes(text: "Remove the route").and(satisfy { _1["href"] == remove })
    dump("takeover-stopped")

    get instance_path(vm, tab:)
    expect(page.at_css("#route_app-hostilecity-net .sta").text.squish).to include("Not finished", "Change ##{change.id} stopped")
    get instance_path(vm, tab:, route: "edit", hostname: host)
    expect(page.at_css("#service_dialog").text.squish).to include("Change ##{change.id} for cloudflared's services is still open. Review change ##{change.id}")
    get remove
    expect(page.at_css("#route_stopped").text.squish).to eq("Takes the place of change ##{change.id}, which stopped. If its DNS record still points to another tunnel, it is left as it is.")
    expect(page.at_css("#service_dialog button[type=submit]")).not_to be_key("disabled")
    dump("takeover-stopped-remove")
    post tunnel_route_instance_path(vm), params: { tunnel_route: { operation: "remove", route: host } }
    expect(response).to redirect_to(change_request_path(ChangeRequest.last))
    expect(change.reload).to have_attributes(state: "superseded", superseded_by: ChangeRequest.last)
  end

  it "adds, edits and removes routes in dialogs, each opening a change, and refuses in the dialog" do
    installed!
    read!
    get instance_path(vm, tab:, route: "add")
    dump("tunnel-route-add")
    expect(page.at_css("#service_dialog_title").text).to eq("Add a route to apps")
    expect(page.css("#tunnel_route_zone option").map(&:text)).to eq([ "hostilecity.net" ])
    expect(page.css("#tunnel_route_vm option").map(&:text)).to eq([ "", "cloudflared", "console", "fleet-api", "prod-shadetree", "stg-shadetree" ])
    expect(page.css("#tunnel_route_scheme option").map(&:text)).to eq([ "HTTPS, verifying the origin's certificate", "HTTP" ])
    post tunnel_route_instance_path(vm), params: { tunnel_route: { operation: "add", hostname: "console", zone: "hostilecity.net", vm: "console", port: "443", scheme: "https" } }
    change = ChangeRequest.order(:id).last
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:notice]).to eq("Route console.hostilecity.net to console:443 on cloudflared's tunnel. It needs your approval once it is ready.")
    expect(change.files.last.dig("tunnel", "routes")).to include("console.hostilecity.net")

    get instance_path(vm, tab:, route: "edit", hostname: "stg-shadetree.hostilecity.net")
    expect(page.at_css("#service_dialog .svc-callout").text).to include("Change ##{change.id} for cloudflared's services is still open.")
    expect(page.at_css("#service_dialog button[type=submit]")["disabled"]).to eq("disabled")
    change.update!(state: "rejected")
    get instance_path(vm, tab:, route: "edit", hostname: "stg-shadetree.hostilecity.net")
    dump("tunnel-route-edit")
    expect(page.at_css("#service_dialog_title").text).to eq("Edit stg-shadetree.hostilecity.net")
    expect(page.at_css("#tunnel_route_vm option[selected]").text).to eq("stg-shadetree")
    expect(page.at_css("#service_dialog").text).to include("To change the hostname, add a new route and remove this one.")
    post tunnel_route_instance_path(vm), params: { tunnel_route: { operation: "edit", route: "stg-shadetree.hostilecity.net", vm: "stg-shadetree", port: "443", scheme: "https" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#service_dialog [role=alert]").text.squish).to eq("Nothing was opened. These are the services main has already: nothing to change.")
    post tunnel_route_instance_path(vm), params: { tunnel_route: { operation: "edit", route: "stg-shadetree.hostilecity.net", vm: "stg-shadetree", port: "8443", scheme: "http" } }
    edit = ChangeRequest.order(:id).last
    expect(response).to redirect_to(change_request_path(edit))
    expect(edit.files.size).to eq(1)
    edit.update!(state: "rejected")

    get instance_path(vm, tab:, route: "remove", hostname: "fleet.hostilecity.net")
    dump("tunnel-route-remove")
    expect(page.at_css("#service_dialog_title").text).to eq("Remove fleet.hostilecity.net?")
    expect(page.at_css("#service_dialog").text).to include("Its DNS record is deleted, so the hostname stops working.")
    post tunnel_route_instance_path(vm), params: { tunnel_route: { operation: "remove", route: "fleet.hostilecity.net" } }
    removal = ChangeRequest.order(:id).last
    expect(response).to redirect_to(change_request_path(removal))
    expect(removal.files.last.dig("tunnel", "routes")).not_to include("fleet.hostilecity.net")
    removal.update!(state: "rejected")

    post tunnel_route_instance_path(vm), params: { tunnel_route: { operation: "add", hostname: "shadetree", zone: "hostilecity.net", vm: "prod-shadetree", port: "443" } }
    expect(response).to redirect_to(instance_path(vm, tab:, route: "edit", hostname: "shadetree.hostilecity.net"))
    expect(flash[:alert]).to eq("shadetree.hostilecity.net is already a route: edit it instead.")
    # HOSTNAME-FIELD: an instance's DNS name is its own address, never a public hostname.
    Instance.create!(tenant: "apps", name: "blog", address: "module.blog", in_git: true, in_state: true, dns_name: "blog.hostilecity.net")
    post tunnel_route_instance_path(vm), params: { tunnel_route: { operation: "add", hostname: "blog", zone: "hostilecity.net", vm: "prod-shadetree", port: "443" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#service_dialog, dialog").text).to include("blog.hostilecity.net is blog's DNS name. Choose another")
    post tunnel_route_instance_path(vm), params: { tunnel_route: { operation: "add", hostname: "shop", zone: "hostilecity.net", vm: "prod-shadetree", port: "99999" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#service_dialog_title").text).to eq("Add a route to apps")
    expect(page.at_css("#tunnel_route_hostname")["value"]).to eq("shop")
    expect(page.at_css("#tunnel_route_port_error").text.squish).to eq("Port must be a port from 1 to 65535")
    post tunnel_route_instance_path(vm), params: { tunnel_route: { operation: "rename" } }
    expect(response).to have_http_status(:unprocessable_content)
    post tunnel_route_instance_path(vm), params: { tunnel_route: "x" }
    expect(response).to have_http_status(:unprocessable_content)

    get instance_path(vm, tab:, route: "edit", hostname: "gone.hostilecity.net")
    expect(page.at_css("#service_dialog .svc-callout").text).to eq("gone.hostilecity.net isn't one of cloudflared's routes any more.")
    expect(page.at_css("#service_dialog button[type=submit]")["disabled"]).to eq("disabled")
  end

  it "says of its latest changes what Activity does: one that was applied but whose follow-up failed didn't finish" do
    change = installed!
    recent = -> { get(instance_path(vm, tab:)) && Nokogiri::HTML(response.body).at_css("#tunnel_runs li").then { [ _1.text.squish[/tunnel on cloudflared in apps (.*?) ·/i, 1], _1.at_css(".ico")["class"] ] } }
    expect(recent.call).to eq([ "Done", "ico grn" ])
    change.update_columns(fleet_state: "retire_failed")
    expect(ChangePage.new(change.reload).status.first).to eq("bad")
    expect(recent.call).to eq([ "Didn't finish", "ico red" ])
  end
end
