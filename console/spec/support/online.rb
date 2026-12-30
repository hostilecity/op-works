# What an app needs to go online (ONLINE-ONE-CHANGE): Cloudflare tested, tunnels, and lists of who may sign in.
module OnlineHelpers
  ACCOUNT = ("0123456789abcdef" * 2).freeze

  def installed_on!(instance, services)
    InstanceService.create!(tenant: instance.tenant, name: instance.name, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current)
  end

  # A tunnel as main has it, by the change that installed it.
  def tunnel_on!(instance, name:, routes: [], services: {})
    has = services.merge(ServiceCatalog::TUNNEL => { "tunnel_name" => name, "routes" => routes.presence }.compact)
    installed_on!(instance, has)
    ChangeRequest.create!(root: instance.tenant, title: "Install Cloudflare Tunnel on #{instance.name}", kind: "services", state: "applied", merge_sha: "c" * 40, merged_at: 1.day.ago,
                          files: [ { "services" => { "name" => instance.name, "services" => has } },
                                   { "tunnel" => { "name" => instance.name, "tunnel_name" => name, "account_id" => ACCOUNT, "dns_zone" => "example.net", "routes" => routes.map { _1["hostname"] } } } ], **ChangeRequest.requested_by(create(:operator)))
  end

  # Cloudflare's last test: its zones and tunnels, and what it found of Access.
  def cloudflare_for_apps!(*zones, account: ACCOUNT, missing: false, one_time_pin: true, apps: [])
    integration = cloudflare_checked!(*(zones.presence || [ "example.net" ]), account:)
    unless missing
      login = { "onetimepin" => one_time_pin ? "yes" : "no" }
      integration.update_columns(check_results: integration.check_results + [ { "ok" => true, "text" => "The zones are in account example-org", "access_account" => { "id" => ACCOUNT, "name" => "example-org" } },
                                                                              { "ok" => true, "text" => "Lists Access applications", "access_apps" => { "domains" => apps.join(",") } },
                                                                              { "ok" => true, "text" => "Lists identity providers", "access_login" => login } ])
    end
    integration
  end

  def allow_list!(name = "owner-only", *emails) = AccessAllowList.create!(name:).tap { |list| (emails.presence || [ "jane@example.com" ]).each { list.members.create!(email: _1) } }

  def app!(tenant, name, family: "debian13", **attributes)
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, network: "tenant", dns_name: "#{name}.example.net", family:, power_state: "on", observed_at: Time.current, **attributes)
  end
end

RSpec.configure { |config| config.include OnlineHelpers }
