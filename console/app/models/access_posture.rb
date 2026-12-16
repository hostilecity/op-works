# What a VM's place on the network means for its access (ACCESS-V3; mockups access-v3*.html): which sources its inbound
# rules may come from, the rows OPNsense has for it whatever its access file says (built in), and the posture strip's
# chips. The one place both say it: today's behaviour, as AccessRequest::ACCEPTED (ADR 0021 section 2), modules/access
# and modules/tenant enforce it. The proposed posture rules (spec access-v3.md: private takes protected tenants, protected
# and private have no web egress) change this class, with the ADR amending ADR 0021, and nothing else in the views.
#
# tenant: the VM's tenant (a new Tenant), or nil for a VM still on a legacy /24 (network: which one, or nil if unknown).
class AccessPosture
  # A row of a rule list that isn't the owner's: ports and their service names, what it reaches or comes from (kind picks
  # the icon), a short line under it, and its note.
  Builtin = Data.define(:ports, :service, :kind, :label, :detail, :note)
  # A posture strip chip: tone :yes, :no or nil, and its icon.
  Chip = Data.define(:text, :tone, :icon)

  # modules/tenant's block of every private range (sequence 8900), after the grants and before the web.
  PRIVATE_RANGES = [ "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16" ].freeze

  attr_reader :tenant, :network

  def initialize(tenant:, network: nil)
    @tenant = tenant
    @network = network
  end

  def legacy? = tenant.nil?

  def posture = tenant&.posture

  # The kinds of source (AccessRequest's from: tenant, network, instance, internet) its inbound rules may come from. A VM
  # on a legacy /24 takes every kind, as before tenants. source_tenant, for a tenant source: unused today; the proposed
  # private posture takes only protected tenants.
  def accepts?(from, source_tenant: nil) = legacy? || AccessRequest.accepted_by(posture).include?(from.to_s)

  # Why a source can't be picked, in one line, or nil when it can.
  def source_refusal(from, source_tenant: nil)
    return "Same tenant: already allowed." if from.to_s == "tenant" && tenant && source_tenant&.key == tenant.key
    return nil if accepts?(from, source_tenant:)
    return "#{posture.capitalize} takes no rules today." if AccessRequest.accepted_by(posture).empty?
    return "#{posture.capitalize} never takes internet traffic. Use the Cloudflare tunnel on lb." if from.to_s == "internet"

    "#{posture.capitalize} doesn't take this kind of source."
  end

  # Why no inbound rule can be added at all (a posture that takes no source), or nil.
  def rules_refusal
    return nil if legacy? || AccessRequest.accepted_by(posture).any?

    "#{posture.capitalize} takes no rules from other tenants, legacy /24s or the internet today: only the management network's SSH."
  end

  def chips
    return [ Chip.new("Same /24: not filtered", :no, :ban), Chip.new("Inbound: by rule", nil, :in), Chip.new("Outbound: OPNsense defaults", nil, :out) ] if legacy?

    inbound = case posture
    when "public" then Chip.new("Inbound: by rule, internet too", nil, :in)
    when "protected" then Chip.new("Inbound: by rule", nil, :in)
    else Chip.new("Inbound: management SSH only", :no, :ban)
    end
    [ Chip.new("Inside tenant: open", :yes, :check), inbound,
      *(Chip.new("Internet inbound: never", :no, :ban) unless posture == "public"),
      Chip.new("Outbound: web and rules", nil, :out) ]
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
  # the web (8910), and the block of anything else (9000). None on a legacy /24, whose outbound traffic follows OPNsense's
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
      Builtin.new(ports: "80, 443", service: "http, https", kind: :internet, label: "Internet", detail: "every tenant today", note: "Web out: package mirrors and image pulls"),
      Builtin.new(ports: "Any", service: "all ports", kind: :block, label: "Anything else", detail: "blocked", note: "Every other destination") ]
  end

  private

  def setting = (defined?(@setting) ? @setting : (@setting = NetworkSetting.latest))

  # legacy_protected and 10.27.0.0/24 read "Legacy protected /24"; any other name as it is, humanized.
  def management_label(name, net)
    legacy = name.to_s.match(/\Alegacy_(public|protected|private)\z/)
    legacy && net.to_s.end_with?("/24") ? "Legacy #{legacy[1]} /24" : name.to_s.humanize
  end
end
