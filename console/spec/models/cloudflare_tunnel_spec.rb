require "rails_helper"

# Cloudflare Tunnel as a marketplace app (CLOUDFLARE-TUNNEL-SERVICE, FR-6.8): its catalog types, its install and Remove
# with the tunnel file beside the services file, its routes (TunnelRoute), and the change's files. A root and instances
# of the spec's own; nothing here is the live inventory.
RSpec.describe "Cloudflare Tunnel" do
  let(:operator) { create(:operator) }
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:account) { "fedcba9876543210fedcba9876543210" }
  let(:services_path) { "tf-config/tenants/apps/instance_cloudflared.services.yml" }
  let(:tunnel_path) { "tf-config/tenants/apps/instance_cloudflared.tunnel.tf" }
  let!(:tenant) { new_tenant!("apps", root_written: true) }
  let!(:instance) do
    Instance.create!(tenant: "apps", name: "cloudflared", address: "module.cloudflared", in_git: true, in_state: true, dns_name: "cloudflared-vm.hostilecity.net", observed_at: Time.current)
  end
  let(:route) { { "hostname" => "shadetree.hostilecity.net", "vm" => "prod-shadetree", "port" => 443, "scheme" => "https" } }

  before do
    StoredCatalog.record!(catalog:, commit_sha: "a" * 40)
    cloudflare_checked!("hostilecity.net", account:)
    Instance.create!(tenant: "apps", name: "prod-shadetree", address: "module.prod-shadetree", in_git: true, in_state: true)
  end

  def recorded(services) = InstanceService.create!(tenant: "apps", name: "cloudflared", state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)

  # The install's change, merged: main's tunnel file, as the tab and route changes read it.
  def installed!(routes: [], zones: nil, tunnel: { "tunnel_name" => "apps" })
    recorded(ServiceCatalog::TUNNEL => tunnel.merge(routes.any? ? { "routes" => routes } : {}))
    ChangeRequest.create!(root: "apps", title: "Install Cloudflare Tunnel", kind: "services", state: "applied", merge_sha: "c" * 40, merged_at: 1.day.ago,
                          files: [ { "services" => { "name" => "cloudflared", "services" => { ServiceCatalog::TUNNEL => tunnel } } },
                                   { "tunnel" => { "name" => "cloudflared", "tunnel_name" => "apps", "account_id" => account, "dns_zone" => "hostilecity.net", "routes" => routes.map { _1["hostname"] }, "zones" => zones }.compact } ],
                          **ChangeRequest.requested_by(operator))
  end

  describe ServiceCatalog do
    it "reads the tunnel's entry: a tab labelled Tunnel, a label and routes, and a Remove that uninstalls" do
      entry = catalog.fetch(ServiceCatalog::TUNNEL)
      expect(entry).to have_attributes(title: "Cloudflare Tunnel", category: "networking", icon: "tunnel", tunnel?: true, tab?: true, tab_title: "Tunnel", uninstalls?: true, ports: [], depends_on: [])
      expect(entry.inputs.transform_values { _1["type"] }).to eq("tunnel_name" => "label", "routes" => "routes")
      expect(catalog.fetch("docker").tab_title).to eq("Docker")
    end

    it "checks routes: hostnames, instances, ports and schemes, no hostname twice" do
      good = { "tunnel_name" => "apps", "routes" => [ route, route.merge("hostname" => "fleet.hostilecity.net", "port" => 8080, "scheme" => "http") ] }
      expect(catalog.check_inputs(ServiceCatalog::TUNNEL, good)).to eq(good)
      bad = ->(routes) { { "tunnel_name" => "apps", "routes" => routes } }
      [ [ route, route ], [], [ route.merge("hostname" => "*.hostilecity.net") ], [ route.merge("vm" => "Prod") ], [ route.merge("port" => 0) ], [ route.merge("port" => "443") ],
        [ route.merge("scheme" => "tcp") ], [ route.merge("path" => "/") ], [ route.merge("hostname" => 42) ], [ "shadetree.hostilecity.net" ], "routes" ].each do |routes|
        expect { catalog.check_inputs(ServiceCatalog::TUNNEL, bad.(routes)) }.to raise_error(ServiceCatalog::Invalid, "cloudflare_tunnel.routes isn't a valid routes"), routes.inspect
      end
      expect { catalog.check_inputs(ServiceCatalog::TUNNEL, { "tunnel_name" => "Apps" }) }.to raise_error(ServiceCatalog::Invalid, "cloudflare_tunnel.tunnel_name isn't a valid label")
    end
  end

  describe ServicesRequest do
    it "installs the tunnel with its tunnel file, no routes, in the account the check recorded and the instance's own zone" do
      request = ServicesRequest.install(instance:, service: ServiceCatalog::TUNNEL, inputs: { ServiceCatalog::TUNNEL => { "tunnel_name" => "apps", "routes" => "x" } })
      expect(request.services).to eq(ServiceCatalog::TUNNEL => { "tunnel_name" => "apps" }) # routes are never typed
      change = request.submit!(actor: operator)
      expect(change.files.last).to eq("tunnel" => { "name" => "cloudflared", "tunnel_name" => "apps", "account_id" => account, "dns_zone" => "hostilecity.net", "install" => true, "routes" => [] })
      expect(change).to have_attributes(target_path: services_path, tunnel?: true, removes_tunnel?: false, title: "Install Cloudflare Tunnel on cloudflared in apps")
      expect(change.tunnel_values).to include("tunnel_name" => "apps")
      expect(change.paths).to eq([ services_path, tunnel_path ])
      expect(change.file_operations.last.last).to be_a(Generated::TunnelFile)
    end

    let(:install) { -> { ServicesRequest.install(instance:, service: ServiceCatalog::TUNNEL, inputs: { ServiceCatalog::TUNNEL => { "tunnel_name" => "apps" } }).tap(&:validate).errors.full_messages } }

    it "refuses an install without the check's account, saying which of the reasons it is" do
      integration = cloudflare_checked!("hostilecity.net")
      passed = integration.check_results
      found = lambda do |text|
        integration.update_columns(check_results: [ *passed, { "ok" => false, "optional" => true, "text" => text } ])
        install.()
      end
      # In the check's own words (spec/services/integrations has it write them).
      expect(found.("#{Integrations::Checks::Cloudflare::NO_TUNNELS}: Authentication error: give the token Account, Cloudflare Tunnel, Edit, for Cloudflare Tunnel"))
        .to eq([ "The Cloudflare token lacks Account › Cloudflare Tunnel › Edit (Settings, Integrations shows it as not available): add it to the token, then test Cloudflare again." ])
      expect(found.("#{Integrations::Checks::Cloudflare::NO_ONE_ACCOUNT}: Cloudflare Tunnel needs it"))
        .to eq([ "Cloudflare Tunnel needs every zone in Settings, Integrations to be in one Cloudflare account, and the last test couldn't tell which: check the zones, then test Cloudflare again." ])
      expect(found.("Optional: can't list Access applications (no): give the token Access: Apps and Policies Edit, for Cloudflare Access"))
        .to eq([ "Cloudflare's last test didn't look for tunnels: test it again in Settings, Integrations." ])

      expect(found.("#{Integrations::Checks::Cloudflare::NOT_LISTED}: HTTP 503: test again"))
        .to eq([ "Cloudflare's tunnels couldn't be listed at the last test: test it again in Settings, Integrations." ])
      # A test from before Cloudflare Tunnel (2026-12-17) passed, and says nothing of it.
      integration.update_columns(check_results: passed)
      expect(install.()).to eq([ "Cloudflare's last test didn't look for tunnels: test it again in Settings, Integrations." ])

      untested = [ "Cloudflare isn't checked yet: run its connection test in Settings, Integrations." ]
      failed = [ "Cloudflare's last connection test failed: fix it in Settings, Integrations, and test again." ]
      integration.update_columns(last_check_state: "failed")
      expect(install.()).to eq(failed)
      integration.update_columns(credential_set_at: 1.minute.from_now) # another token saved since that test
      expect(install.()).to eq(untested)
      integration.update_columns(last_check_state: "passed")
      expect(install.()).to eq(untested)
      integration.update_columns(last_check_state: nil, last_checked_at: nil)
      expect(install.()).to eq(untested)
      integration.destroy!
      expect(install.()).to eq([ "Cloudflare isn't set up: set it up in Settings, Integrations." ])
    end

    it "refuses an install with the instance's zone outside the token's" do
      cloudflare_checked!("example.org", account:)
      expect(install.()).to eq([ "cloudflared's record is in hostilecity.net, which the Cloudflare token can't edit: Cloudflare Tunnel needs it." ])
      instance.update!(dns_name: nil, file_values: { "dns_zone" => "example.org" })
      expect(install.()).to be_empty
      instance.update!(file_values: nil)
      expect(install.()).to eq([ "cloudflared's record is in no zone, which the Cloudflare token can't edit: Cloudflare Tunnel needs it." ])
    end

    it "refuses Edit settings, and a Remove while routes are there; a Remove without routes deletes the tunnel file" do
      installed!(routes: [ route ])
      edit = ServicesRequest.edit(instance:, service: ServiceCatalog::TUNNEL, inputs: { ServiceCatalog::TUNNEL => { "tunnel_name" => "other" } })
      expect(edit.tap(&:validate).errors.full_messages).to eq([ "Cloudflare Tunnel's routes are changed on its Tunnel tab; its name is the tunnel's in Cloudflare." ])
      remove = ServicesRequest.remove(instance:, service: ServiceCatalog::TUNNEL)
      expect(remove.tap(&:validate).errors.full_messages).to eq([ "Remove cloudflared's routes first: each one's DNS record goes with its own change." ])

      InstanceService.for(instance).update!(services: { ServiceCatalog::TUNNEL => { "tunnel_name" => "apps" } })
      change = ServicesRequest.remove(instance:, service: ServiceCatalog::TUNNEL).submit!(actor: operator)
      expect(change.files).to eq([ { "services" => { "name" => "cloudflared", "services" => {}, "uninstall" => [ ServiceCatalog::TUNNEL ], "content" => change.files.first["services"]["content"] } },
                                   { "delete" => tunnel_path } ])
      expect(change).to have_attributes(tunnel?: true, removes_tunnel?: true, tunnel_values: nil, paths: [ services_path, tunnel_path ])
    end
  end

  describe TunnelRoute do
    def route_form(operation, **params) = TunnelRoute.new(instance:, operation:, params:)

    it "adds a route as a change of both files, the hostname in the tunnel's zone, the record values from main's tunnel file" do
      installed!
      form = route_form("add", hostname: "Shadetree", zone: "hostilecity.net", vm: "prod-shadetree", port: "443", scheme: "https")
      expect([ form.zones, form.targets, form.dns_zone ]).to eq([ [ "hostilecity.net" ], %w[cloudflared prod-shadetree], "hostilecity.net" ])
      change = form.submit!(actor: operator)
      expect(change).to have_attributes(title: "Route shadetree.hostilecity.net to prod-shadetree:443 on cloudflared's tunnel", tunnel?: true)
      expect(change.files.first.dig("services", "services", ServiceCatalog::TUNNEL, "routes")).to eq([ route ])
      expect(change.files.last).to eq("tunnel" => { "name" => "cloudflared", "tunnel_name" => "apps", "account_id" => account, "dns_zone" => "hostilecity.net", "routes" => [ "shadetree.hostilecity.net" ] })
    end

    it "edits a route's target in the services file alone, and removes one with its record" do
      installed!(routes: [ route, route.merge("hostname" => "fleet.hostilecity.net", "vm" => "cloudflared") ])
      edit = route_form("edit", route: "shadetree.hostilecity.net", vm: "cloudflared", port: "8443", scheme: "http")
      expect([ edit.vm, edit.port, edit.scheme ]).to eq([ "cloudflared", "8443", "http" ])
      change = edit.submit!(actor: operator)
      expect(change).to have_attributes(title: "Route shadetree.hostilecity.net to cloudflared:8443 (HTTP) on cloudflared's tunnel", tunnel?: false)
      expect(change.files.size).to eq(1)
      change.update_columns(state: "rejected")

      kept = route_form("edit", route: "shadetree.hostilecity.net")
      expect([ kept.vm, kept.port, kept.scheme ]).to eq([ "prod-shadetree", "443", "https" ]) # main's, for the dialog
      expect(kept.tap(&:validate).errors.full_messages).to eq([ "These are the services main has already: nothing to change." ])

      removal = route_form("remove", route: "fleet.hostilecity.net").submit!(actor: operator)
      expect(removal).to have_attributes(title: "Remove route fleet.hostilecity.net from cloudflared's tunnel", tunnel?: true)
      expect(removal.files.last.dig("tunnel", "routes")).to eq([ "shadetree.hostilecity.net" ])
    end

    # TUNNEL-ZONES.
    describe "in another zone" do
      let(:org) { { "name" => "example.org", "id" => Digest::MD5.hexdigest("example.org") } }
      let(:app) { route.merge("hostname" => "app.example.org") }

      before { cloudflare_checked!("aaa.net", "example.org", "hostilecity.net", "dev.hostilecity.net", account:) }

      def errors(hostname, zone) = route_form("add", hostname:, zone:, vm: "prod-shadetree", port: "443").tap(&:validate).errors.full_messages

      it "offers every zone of the token, the tunnel's own first, and writes the route's zone with it" do
        installed!(routes: [ route ])
        expect(route_form("add").zones).to eq([ "hostilecity.net", "aaa.net", "dev.hostilecity.net", "example.org" ])
        change = route_form("add", hostname: "app", zone: "example.org", vm: "prod-shadetree", port: "443").submit!(actor: operator)
        expect(change.files.last["tunnel"]).to include("dns_zone" => "hostilecity.net", "routes" => %w[app.example.org shadetree.hostilecity.net], "zones" => { "app.example.org" => org })
        expect([ change.tunnel_zone("app.example.org"), change.tunnel_zone("shadetree.hostilecity.net") ]).to eq([ "example.org", "hostilecity.net" ])
        change.update_columns(state: "applied", merge_sha: "d" * 40, merged_at: Time.current)
        recorded = InstanceService.last.tap { _1.update!(services: change.files.first.dig("services", "services")) }
        another = route_form("add", hostname: "shop", zone: "hostilecity.net", vm: "prod-shadetree", port: "443").submit!(actor: operator)
        expect(another.files.last["tunnel"]).to include("zones" => { "app.example.org" => org }).and(satisfy { !_1.key?("leaving") })
        another.update_columns(state: "rejected")
        gone = route_form("remove", route: "app.example.org").submit!(actor: operator)
        expect(gone.files.last["tunnel"]).to include("routes" => [ "shadetree.hostilecity.net" ], "leaving" => { "app.example.org" => {} }, "zones" => { "app.example.org" => org })
        gone.update_columns(state: "applied", merge_sha: "e" * 40, merged_at: 1.minute.from_now)
        recorded.update!(services: gone.files.first.dig("services", "services"))
        after = route_form("add", hostname: "shop", zone: "hostilecity.net", vm: "prod-shadetree", port: "443").submit!(actor: operator)
        expect(after.files.last["tunnel"].keys).to match_array(%w[name tunnel_name account_id dns_zone routes])
      end

      it "takes the zone the hostname is in where one is in another, and never the name of a zone" do
        installed!
        expect(errors("app.dev", "hostilecity.net")).to eq([ "Zone app.dev.hostilecity.net belongs in dev.hostilecity.net: choose that zone" ])
        expect(errors("dev", "hostilecity.net")).to eq([ "Hostname dev.hostilecity.net is a zone of its own: its records are there" ])
        expect(errors("app", "dev.hostilecity.net")).to eq([])
        expect(Integrations::Cloudflare.zone_of("shopexample.org")).to be_nil # which only ends as example.org does
      end

      it "leaves a route from before where it is, though a zone of the token is nearer by now" do
        nested = route.merge("hostname" => "app.dev.hostilecity.net")
        installed!(routes: [ nested ])
        change = route_form("add", hostname: "shop", zone: "hostilecity.net", vm: "prod-shadetree", port: "443").submit!(actor: operator)
        expect(change.files.last["tunnel"]).not_to have_key("zones")
      end

      it "offers only the tunnel's own while the zones aren't known to be in its account, and none without its own" do
        installed!
        cloudflare_checked!("example.org", "hostilecity.net", account: "0" * 32)
        expect(route_form("add").zones).to eq([ "hostilecity.net" ])
        cloudflare_checked!("example.org", "hostilecity.net")
        expect(errors("app", "example.org")).to eq([ "Zone example.org isn't a zone the Cloudflare token can edit in the tunnel's account" ])
        cloudflare_checked!("example.org", account:)
        expect(errors("app", "example.org")).to eq([ "Zone example.org can't be used: the Cloudflare token can't edit hostilecity.net, the tunnel's own zone" ])
      end

      it "edits and removes a route whose zone the token can't edit any more, and adds nothing meanwhile" do
        installed!(routes: [ route, app ], zones: { "app.example.org" => org })
        expect(route_form("remove", route: "app.example.org").lost_zone).to be_nil
        cloudflare_checked!("hostilecity.net", account:)
        expect(route_form("remove", route: "app.example.org").lost_zone).to eq("example.org")
        expect(route_form("remove", route: "shadetree.hostilecity.net").lost_zone).to be_nil
        expect(errors("shop", "hostilecity.net")).to eq([ "The Cloudflare token can't edit example.org any more, so nothing can be added while app.example.org is a route. Give the token that zone, or remove the route." ])
        edit = route_form("edit", route: "app.example.org", vm: "cloudflared").submit!(actor: operator)
        expect(edit.files.size).to eq(1)
        edit.update_columns(state: "rejected")
        expect(route_form("remove", route: "app.example.org").submit!(actor: operator).files.last["tunnel"]).to include("leaving" => { "app.example.org" => {} })
      end

      it "removes no other route meanwhile, and takes no zone for lost when Cloudflare's test failed" do
        com = { "name" => "example.com", "id" => "d" * 32 }
        installed!(routes: [ route, app, route.merge("hostname" => "app.example.com") ], zones: { "app.example.org" => org, "app.example.com" => com })
        cloudflare_checked!("example.com", "hostilecity.net", account:)
        words = "The Cloudflare token can't edit example.org any more, so nothing else can be removed while app.example.org is a route."
        removing = ->(host) { route_form("remove", route: host).tap(&:validate).errors.full_messages }
        expect(removing.("shadetree.hostilecity.net")).to eq([ "#{words} Give the token that zone, or remove that route first." ])
        expect(removing.("app.example.org")).to eq([])
        cloudflare_checked!("hostilecity.net", account:)
        expect(removing.("app.example.com")).to eq([ "#{words} Give the token that zone first." ])
        Integration.for("cloudflare").update_columns(last_check_state: "failed")
        form = route_form("remove", route: "app.example.org")
        expect([ form.lost_zone, form.held ]).to eq([ nil, nil ])
      end

      it "says of each zone's hostnames which are on another tunnel" do
        installed!(routes: [ route ])
        integration = Integration.for("cloudflare")
        integration.update_columns(check_results: integration.check_results.map { |one| one["zone"] ? one.merge("zone" => one["zone"].merge("tunneled" => { "x.#{one['zone']['name']}" => "t", "shadetree.#{one['zone']['name']}" => "t" })) : one })
        expect(route_form("add").elsewhere.keys).to match_array(%w[aaa.net example.org hostilecity.net dev.hostilecity.net].map { "x.#{_1}" } + %w[shadetree.aaa.net shadetree.example.org shadetree.dev.hostilecity.net])
      end
    end

    it "drops the routes input with the last route" do
      installed!(routes: [ route ])
      change = route_form("remove", route: "shadetree.hostilecity.net").submit!(actor: operator)
      expect(change.files.first.dig("services", "services")).to eq(ServiceCatalog::TUNNEL => { "tunnel_name" => "apps" })
      expect(change.files.last.dig("tunnel", "routes")).to eq([])
    end

    it "refuses a hostname another route has, a bad name, another zone, an unknown target, a bad port, an unknown route and no tunnel" do
      installed!(routes: [ route ])
      duplicate = route_form("add", hostname: "shadetree", vm: "prod-shadetree", port: "443")
      expect(duplicate.submit!(actor: operator)).to be_nil
      expect(duplicate).to be_duplicate
      expect(duplicate.errors.full_messages).to eq([ "shadetree.hostilecity.net is already a route: edit it instead." ])
      errors = ->(operation, **params) { route_form(operation, **params).tap(&:validate).errors.full_messages }
      expect(errors.("add", hostname: "bad_name", vm: "prod-shadetree", port: "443")).to eq([ "Hostname must be a name such as shadetree, or app.staging, without the zone" ])
      expect(errors.("add", hostname: "shop", zone: "example.org", vm: "prod-shadetree", port: "443")).to eq([ "Zone example.org isn't a zone the Cloudflare token can edit in the tunnel's account" ])
      expect(errors.("add", hostname: "#{'a' * 63}.#{'b' * 63}.#{'c' * 63}.#{'d' * 50}", vm: "prod-shadetree", port: "443").first).to end_with("isn't a valid hostname")
      expect(errors.("add", hostname: "shop", vm: "gone", port: "70000")).to eq([ "Vm must be a current instance", "Port must be a port from 1 to 65535" ])
      expect(errors.("edit", route: "nope.hostilecity.net")).to eq([ "nope.hostilecity.net isn't one of cloudflared's routes." ])
      expect(errors.("remove", route: "")).to eq([ "That route isn't one of cloudflared's routes." ])
      expect(errors.("rename", route: "shadetree.hostilecity.net")).to eq([ "That isn't a route operation." ])

      ChangeRequest.create!(root: "apps", title: "Open", kind: "services", state: "waiting_for_approval", files: [ { "services" => { "name" => "cloudflared", "services" => {} } } ],
                            **ChangeRequest.requested_by(operator))
      open = route_form("add", hostname: "shop", vm: "prod-shadetree", port: "443")
      expect(open.submit!(actor: operator)).to be_nil
      expect(open.errors.full_messages.sole).to start_with("Change #")

      InstanceService.for(instance).update!(services: {})
      expect(errors.("add", hostname: "shop")).to eq([ "Cloudflare Tunnel isn't on cloudflared." ])
    end

    it "refuses a change of hostnames when no merged change wrote the tunnel file" do
      recorded(ServiceCatalog::TUNNEL => { "tunnel_name" => "apps" })
      form = route_form("add", hostname: "shop", zone: "hostilecity.net", vm: "prod-shadetree", port: "443")
      expect(form.zones).to be_empty
      expect(form.tap(&:validate).errors.full_messages).to eq([ "Zone hostilecity.net isn't a zone the Cloudflare token can edit" ])
      request = ServicesRequest.new(instance:, services: { ServiceCatalog::TUNNEL => { "tunnel_name" => "apps", "routes" => [ route ] } })
      expect(request.tap(&:validate).errors.full_messages).to eq([ "No merged change wrote cloudflared's tunnel file, so the console can't change its records: install Cloudflare Tunnel again." ])
    end

    it "loses a race for the request lock as the services form does" do
      installed!
      form = route_form("add", hostname: "shop", zone: "hostilecity.net", vm: "prod-shadetree", port: "443")
      expect(form).to be_valid
      allow_any_instance_of(ServicesRequest).to receive(:submit!) do |request, **|
        request.errors.add(:base, "Lost the race.")
        nil
      end
      expect(form.submit!(actor: operator)).to be_nil
      expect(form.errors.full_messages).to eq([ "Lost the race." ])
    end
  end

  describe ChangeRequest do
    def change(files) = ChangeRequest.new(root: "apps", title: "T", kind: "services", files:, **ChangeRequest.requested_by(operator))

    it "takes the services file and its own instance's tunnel file, written or deleted, and nothing else" do
      services = { "services" => { "name" => "cloudflared", "services" => {} } }
      tunnel = { "tunnel" => { "name" => "cloudflared", "tunnel_name" => "apps", "account_id" => account, "dns_zone" => "hostilecity.net", "routes" => [] } }
      expect(change([ services, tunnel ])).to be_valid
      expect(change([ services, { "delete" => tunnel_path } ])).to be_valid
      wrong = "must be the instance's services file, then its tunnel file or that file's deletion"
      expect(change([ services, tunnel.deep_merge("tunnel" => { "name" => "other" }) ]).tap(&:validate).errors[:files]).to include(wrong)
      expect(change([ services, { "delete" => "tf-config/tenants/apps/instance_other.tunnel.tf" } ]).tap(&:validate).errors[:files]).to include(wrong)
      expect(change([ tunnel, services ]).tap(&:validate).errors[:files]).to include(wrong)
      expect(change([ services, { "delete" => "tf-config/tenants/apps/instance_cloudflared.tf" } ]).tap(&:validate).errors[:files]).to include(wrong)
      expect(change([ services ])).to have_attributes(tunnel?: false, tunnel_values: nil)
      expect(ChangeRequest.new(kind: "retire", files: [ { "delete" => "x" } ])).to have_attributes(tunnel?: false, tunnel_values: nil, removes_tunnel?: false)
    end
  end

  it "takes the account the last passing check recorded, not when the token couldn't list its tunnels, whose zones still go to Request instance" do
    expect(Integrations::Cloudflare.account_id).to eq(account)
    integration = Integration.for("cloudflare")
    integration.update_columns(check_results: integration.check_results.map { _1["account"] ? _1.merge("ok" => false, "optional" => true) : _1 })
    expect(Integrations::Cloudflare.account_id).to be_nil
    expect(Integrations::Cloudflare.zones.map(&:name)).to eq([ "hostilecity.net" ])
    cloudflare_checked!("hostilecity.net", state: "failed", account:)
    expect(Integrations::Cloudflare.account_id).to be_nil
  end

  it "isn't offered at request; Retire removes it in the same change, and Move is refused while it is on the instance (owner, 2026-12-17)" do
    expect(VmRequest.new(tenant:).service_cards.map(&:name)).not_to include(ServiceCatalog::TUNNEL)
    expect(VmRequest.new(tenant:, services: { "selected" => { ServiceCatalog::TUNNEL => "1", "docker" => "1" } }).chosen).to eq([ "docker" ])
    installed!
    allow(ChangeRequest).to receive(:generated_values).and_return({ "disk_label" => "disk0" })
    retire = RetireRequest.new(instance:)
    expect(retire).to have_attributes(refusal: nil, tunnel?: true)
    change = retire.submit!(actor: operator)
    expect(change.files).to eq([ { "delete" => "tf-config/tenants/apps/instance_cloudflared.tf" }, { "delete" => tunnel_path } ])
    expect(change).to have_attributes(kind: "retire", deletes_tunnel?: true, target_path: "tf-config/tenants/apps/instance_cloudflared.tf")
    wrong = ChangeRequest.new(root: "apps", title: "T", kind: "retire", files: [ { "delete" => "tf-config/tenants/apps/instance_cloudflared.tf" }, { "delete" => "tf-config/tenants/apps/instance_other.tunnel.tf" } ],
                              **ChangeRequest.requested_by(operator))
    expect(wrong.tap(&:validate).errors[:files]).to include("must be the instance's file, then its tunnel file, for a retire")
    instance.update!(power_state: "on")
    expect(MoveRequest.new(instance:).refusal).to eq("Cloudflare Tunnel is on cloudflared: remove Cloudflare Tunnel first (from its Tunnel tab), then install it again in the new tenant.")
    InstanceService.for(instance).update!(services: {})
    expect(RetireRequest.new(instance:).tunnel?).to be(false)
  end
end
