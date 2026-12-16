# What a VM's place on the network means for its access (ACCESS-V3; mockups access-v3*.html): which sources its inbound
# rules may come from, and the rows OPNsense has for it whatever its access file says (built in). The one place the
# console says it (ADR 0024, amending ADR 0021 section 2; owner, 2026-12-15): AccessRequest, the generated access file
# and a move into a tenant read it here; modules/access and modules/tenant enforce the same in the network project.
#
#   public     takes any tenant, the legacy /24s and VMs on them, and the internet (port forwards); HTTP/HTTPS out built in
#   protected  takes any tenant, the legacy /24s and VMs on them, never the internet; outbound by rule only
#   private    takes only protected tenants; outbound by rule only
#
# Whatever the posture, a tenant keeps DNS and time to its gateway, the baseline (tenant_baseline), SSH from the
# management network (tenant_management), the block of every private range and the final block.
#
# tenant: the VM's tenant (a new Tenant), or nil for a VM still on a legacy /24 (network: which one, or nil if unknown).
class AccessPosture
  # A row of a rule list that isn't the owner's: ports and their service names, what it reaches or comes from (kind picks
  # the icon), a short line under it, and its note.
  Builtin = Data.define(:ports, :service, :kind, :label, :detail, :note)

  # modules/tenant's block of every private range (sequence 8900), after the grants and before the web.
  PRIVATE_RANGES = [ "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16" ].freeze

  # The kinds of source (AccessRequest's from) a tenant of each posture takes grants from.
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

  # The grants of an access file a VM in a tenant of this posture can't hold. A tenant source's posture is its row's; a
  # source that is no current new tenant has none, so a private tenant refuses it.
  def self.refused(posture, grants)
    sources = grants.filter_map { _1["source"].to_s if _1["from"] == "tenant" }
    postures = sources.empty? ? {} : Tenant.current.networked.where(key: sources).pluck(:key, :posture).to_h
    grants.reject { takes?(posture, _1["from"], source_posture: postures[_1["source"].to_s]) }
  end

  def self.limit(posture) = LIMITS[posture.to_s]

  def self.web_egress?(posture) = WEB_EGRESS.include?(posture.to_s)

  attr_reader :tenant, :network

  def initialize(tenant:, network: nil)
    @tenant = tenant
    @network = network
  end

  def legacy? = tenant.nil?

  def posture = tenant&.posture

  # Whether its inbound rules may come from this kind of source (AccessRequest's from: tenant, network, instance,
  # internet), and for a tenant source, from that tenant. A VM on a legacy /24 takes every kind, as before tenants.
  def accepts?(from, source_tenant: nil) = legacy? || self.class.takes?(posture, from, source_posture: source_tenant&.posture)

  # Why a source can't be picked, in one line, or nil when it can.
  def source_refusal(from, source_tenant: nil)
    return "Same tenant: already allowed." if from.to_s == "tenant" && tenant && source_tenant&.key == tenant.key
    return nil if accepts?(from, source_tenant:)
    return internet_refusal if from.to_s == "internet"
    return "#{source_tenant&.posture.to_s.capitalize}: #{posture} never takes traffic from #{source_tenant&.posture} tenants." if from.to_s == "tenant"
    return "#{posture.capitalize} takes only #{TENANT_SOURCES[posture].join(' or ')} tenants. Move the source into one first." if TENANT_SOURCES.key?(posture)

    "#{posture.capitalize} doesn't take this kind of source."
  end

  # Whether it takes any source on a legacy /24 (the /24s themselves, or VMs on them): private offers none.
  def takes_legacy? = accepts?("network") || accepts?("instance")

  def web_egress? = !legacy? && self.class.web_egress?(posture)

  # What every VM of its tenant reaches with no rule of the owner's, for the outbound list's empty state.
  def outbound_summary
    return nil if legacy?
    return "Every VM in #{tenant.name} reaches DNS, time and the web. Anything else needs a rule." if web_egress?

    "Every VM in #{tenant.name} reaches DNS and time only. #{posture.capitalize} tenants reach the internet by rule only: add one per destination."
  end

  # The inbound rows every VM of a tenant has (modules/tenant): its own tenant on every port, and SSH from each
  # management network (tenant_management). None on a legacy /24.
  def inbound_builtins(scope: nil)
    return [] if legacy?

    management = setting&.management.to_h
    ssh = if setting.nil?
      [ Builtin.new(ports: "22/tcp", service: [ "ssh", scope ].compact.join(" · "), kind: :network, label: "Management network",
                    detail: "not read yet", note: "SSH for services, backups and deploys. The next plan of main's network project records where it comes from.") ]
    elsif management.empty?
      [ Builtin.new(ports: "22/tcp", service: [ "ssh", scope ].compact.join(" · "), kind: :block, label: "No management SSH",
                    detail: "tenant_management is empty", note: "Nothing outside the tenant may SSH into it") ]
    else
      management.sort.map do |name, entry|
        Builtin.new(ports: "22/tcp", service: [ "ssh", scope ].compact.join(" · "), kind: :network, label: management_label(name, entry["net"]),
                    detail: entry["net"], note: "Management network: SSH for services, backups and deploys")
      end
    end
    [ Builtin.new(ports: "Any", service: "all ports", kind: :tenant, label: tenant.name, detail: "same tenant", note: "VMs in one tenant reach each other"), *ssh ]
  end

  # The outbound rows every VM of a tenant has (modules/tenant), in its rules' order: DNS to its gateway and time (NTP,
  # NTS-KE), the baseline's destinations (tenant_baseline), the block of every private range your rules don't open (8900),
  # the web (8910, public only), and the block of anything else (9000). None on a legacy /24, whose outbound traffic follows OPNsense's
  # own rules.
  def outbound_builtins
    return [] if legacy?

    baseline = setting&.baseline.to_h.sort.map do |name, entry|
      Builtin.new(ports: "#{entry['port']}/#{entry['protocol'].to_s.downcase}", service: name.tr("_", " "), kind: :gateway, label: entry["net"], detail: "baseline", note: name.humanize)
    end
    [ Builtin.new(ports: "53, 123, 4460", service: "dns, ntp, nts-ke", kind: :gateway, label: "OPNsense", detail: "baseline", note: "DNS to the tenant's gateway, and time"),
      *baseline,
      Builtin.new(ports: "Any", service: "all ports", kind: :block, label: "Private ranges", detail: PRIVATE_RANGES.join(", "),
                  note: "Blocked unless one of your rules allows it: the rest of the homelab, other tenants and the home LAN"),
      *web,
      Builtin.new(ports: "Any", service: "all ports", kind: :block, label: "Anything else", detail: "blocked",
                  note: web_egress? ? "Every other destination" : "Every other destination, the internet included: #{posture} reaches out by rule only") ]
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

  # legacy_protected and 10.27.0.0/24 read "Legacy protected /24"; any other name as it is, humanized.
  def management_label(name, net)
    legacy = name.to_s.match(/\Alegacy_(public|protected|private)\z/)
    legacy && net.to_s.end_with?("/24") ? "Legacy #{legacy[1]} /24" : name.to_s.humanize
  end
end
