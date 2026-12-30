# What a VM's place on the network means for its access (ACCESS-V3; mockups access-v3*.html): which sources its inbound
# rules may come from, and the rows OPNsense has for it whatever its access file says (built in). The one place the
# console says it (ADR 0024, amending ADR 0021 section 2; owner, 2026-12-15): TenantAccessRequest, the generated access files
# and a move into a tenant read it here; modules/access and modules/tenant enforce the same in the network project.
#
#   public     takes any tenant, the VPN, the legacy /24s and VMs on them, and the internet (port forwards); HTTP/HTTPS out built in
#   protected  takes any tenant, the VPN, the legacy /24s and VMs on them, never the internet; outbound by rule only
#   private    takes only protected tenants; outbound by rule only
#
# Whatever the posture, a tenant keeps DNS to its gateway, time (NTP, NTS-KE) to its gateway and to anywhere that is no
# tenant's network, the baseline (tenant_baseline), SSH from the
# management network (tenant_management) and the final block. A public tenant also blocks the private networks first
# (4105, RAILS-WALL), and every private range (8900) before its web rule.
#
# rail: of a tenant with several (ADR 0026), the one it is on, whose posture is what counts; by default the first.
# tenant: the VM's tenant (a new Tenant), or nil for a VM still on a legacy /24 (network: which one, or nil if unknown).
class AccessPosture
  # A row of a rule list that isn't the owner's: ports and their service names, what it reaches or comes from (kind picks
  # the icon), a short line under it, and its note.
  Builtin = Data.define(:ports, :service, :kind, :label, :detail, :note)

  # The kinds of source (a rule's from) a tenant of each posture takes grants from.
  ACCEPTED = { "public" => %w[tenant network instance internet], "protected" => %w[tenant network instance], "private" => %w[tenant] }.freeze

  # The postures a tenant source must have, where a posture limits them: private takes protected tenants only.
  TENANT_SOURCES = { "private" => %w[protected] }.freeze

  # The postures with HTTP and HTTPS out built in (modules/tenant's web rule, 8910). The others reach out by rule only.
  WEB_EGRESS = %w[public].freeze

  # What a posture refuses, for a refusal's words.
  LIMITS = { "protected" => "takes no grants from the internet", "private" => "takes grants only from protected tenants" }.freeze

  def self.accepted_by(posture) = ACCEPTED.fetch(posture.to_s, [])

  # Whether a tenant of this posture takes a grant from this kind of source (and, for a tenant, of this posture).
  def self.takes?(posture, from, source_posture: nil)
    return false unless accepted_by(posture).include?(from.to_s)

    from.to_s != "tenant" || TENANT_SOURCES.fetch(posture.to_s, [ source_posture.to_s ]).include?(source_posture.to_s)
  end

  # The grants of an access file a VM in a tenant of this posture can't hold. A tenant source is one of its rails (TenantRail), whose
  # posture is what counts; one that is no current new tenant's has none, so a private tenant refuses it.
  def self.refused(posture, grants)
    sources = grants.filter_map { _1["source"].to_s if _1["from"] == "tenant" }
    postures = TenantRail.postures(sources)
    grants.reject { takes?(posture, _1["from"], source_posture: postures[_1["source"].to_s]) }
  end

  def self.limit(posture) = LIMITS[posture.to_s]

  def self.web_egress?(posture) = WEB_EGRESS.include?(posture.to_s)

  attr_reader :tenant, :network, :rail

  # What refuses a source on every rail of a tenant's, so that no rule can be from it, or nil. source_tenant: a Tenant, or one of
  # its rails.
  def self.refusal(tenant, from, source_tenant: nil, source: nil)
    refusals = tenant.all_rails.map { |rail| new(tenant:, rail:).source_refusal(from, source_tenant:, source:) }
    refusals.first if refusals.all?
  end

  def initialize(tenant:, network: nil, rail: nil)
    @tenant = tenant
    @rail = rail
    @network = network
  end

  def legacy? = tenant.nil?

  def posture = (rail || tenant)&.posture

  # Whether its inbound rules may come from this kind of source (a rule's from: tenant, network, instance,
  # internet), and for a tenant source, from that tenant. A VM on a legacy /24 takes every kind, as before tenants.
  def accepts?(from, source_tenant: nil) = legacy? || self.class.takes?(posture, from, source_posture: source_tenant&.posture)

  # Why a source can't be picked, in one line, or nil when it can. source: a network's key.
  def source_refusal(from, source_tenant: nil, source: nil)
    if from.to_s == "tenant" && tenant && source_tenant && TenantRail.tenant_of(source_tenant.key) == tenant.key
      return tenant.several_rails? ? "Same tenant: expose the port instead." : "Same tenant: already allowed."
    end
    return nil if accepts?(from, source_tenant:)
    return internet_refusal if from.to_s == "internet"
    return "#{source_tenant&.posture.to_s.capitalize}: #{posture} never takes traffic from #{source_tenant&.posture} tenants." if from.to_s == "tenant"
    return "#{posture.capitalize} takes only #{TENANT_SOURCES[posture].join(' or ')} tenants.#{' Move the source into one first.' unless source == VpnNetwork::KEY}" if TENANT_SOURCES.key?(posture)

    "#{posture.capitalize} doesn't take this kind of source."
  end

  # Whether it takes any source on a legacy /24 (the /24s themselves, or VMs on them): private offers none.
  def takes_legacy? = accepts?("network") || accepts?("instance")

  def web_egress? = !legacy? && self.class.web_egress?(posture)

  # What every VM of its tenant reaches with no rule of the owner's, for the outbound list's empty state.
  def outbound_summary
    return nil if legacy?
    return "Every instance in #{tenant.name} reaches DNS, time and the web. Anything else needs a rule." if web_egress?

    "Every instance in #{tenant.name} reaches DNS and time only. #{outbound_line}: add one per destination."
  end

  # The one line under a protected or private tenant's outbound rules (owner, 2026-12-16: the lists show only what is
  # allowed, blocking is implied); nil where the web is built in or on a legacy /24.
  def outbound_line = legacy? || web_egress? ? nil : "#{posture.capitalize} tenants reach the internet by rule only"

  # The inbound rows every VM of a tenant has (modules/tenant): its own tenant on every port, and SSH from each
  # management network (tenant_management). Only what is allowed (owner, 2026-12-16): with tenant_management empty there
  # is no SSH row (the network project's plan refuses that anyway). None on a legacy /24.
  def inbound_builtins(scope: nil)
    return [] if legacy?

    management = setting&.management.to_h
    ssh = if setting.nil?
      [ Builtin.new(ports: "22/tcp", service: [ "ssh", scope ].compact.join(" · "), kind: :network, label: "Management network",
                    detail: "not read yet", note: "SSH for services, backups and deploys. The next plan of main's network project records where it comes from.") ]
    else
      management.sort.map do |name, entry|
        Builtin.new(ports: "22/tcp", service: [ "ssh", scope ].compact.join(" · "), kind: :network, label: "Management network",
                    detail: entry["net"], note: "Management network: SSH for services, backups and deploys")
      end
    end
    [ Builtin.new(ports: "Any", service: "all ports", kind: :tenant, label: tenant.name, detail: "same tenant", note: "Instances in one tenant reach each other"), *ssh ]
  end

  # The outbound rows every VM of a tenant has (modules/tenant), in its rules' order: DNS to its gateway and time (NTP,
  # NTS-KE), the baseline's destinations (tenant_baseline) and the web (8910, public only). Only what is
  # allowed (owner, 2026-12-16): the blocks (8900, 9000) are implied, not rows. None on a legacy /24, whose outbound
  # traffic follows OPNsense's own rules.
  def outbound_builtins
    return [] if legacy?

    baseline = setting&.baseline.to_h.sort.map do |name, entry|
      Builtin.new(ports: "#{entry['port']}/#{entry['protocol'].to_s.downcase}", service: name.tr("_", " "), kind: :gateway, label: entry["net"], detail: "baseline", note: name.humanize)
    end
    [ Builtin.new(ports: "53, 123, 4460", service: "dns, ntp, nts-ke", kind: :gateway, label: "OPNsense", detail: "baseline", note: "DNS to the tenant's gateway, and time"),
      *baseline,
      *web ]
  end

  private

  def web
    return [] unless web_egress?

    [ Builtin.new(ports: "80, 443", service: "http, https", kind: :internet, label: "Internet", detail: "public posture", note: "Web out, for every public tenant") ]
  end

  def internet_refusal
    return "#{posture.capitalize} never takes internet traffic. Use the Cloudflare tunnel on lb." if posture == "protected"

    "#{posture.capitalize} never takes internet traffic."
  end

  def setting = (defined?(@setting) ? @setting : (@setting = NetworkSetting.latest))
end
