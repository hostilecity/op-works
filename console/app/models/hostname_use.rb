# What has a full DNS name already (HOSTNAME-FIELD). Since an instance is <name>.<domain>, with no -vm, its name and a
# public app's come from the same names, and one name can't be both: the instance's record is its private address, a public
# hostname's its tunnel. So a new instance or a rename is refused a name in use, and a new route or public hostname one
# that is an instance's.
#
# Read from the console's own records: main as the last plans saw it, and the changes that aren't done yet. A record in
# Cloudflare that is none of these is found by the worker, before anything is pushed (Runs::ProposeJob).
class HostnameUse
  # words: a sentence without its end, which says what has it. fix: what to open about it.
  Use = Data.define(:words, :fix)

  # Names that mean something else to every machine in a domain: an instance's own address, and what browsers and Windows
  # look up by themselves for their proxy and their tunnel.
  SPECIAL = %w[localhost wpad isatap].freeze

  class << self
    # An instance's, now or once it is made, or one that a rename still holds. except: a change that doesn't count, by its id.
    def of_instance(name, except: nil)
      if (instance = Instance.current.find_by(dns_name: name)) then Use.new(words: "#{name} is #{instance.name}'s DNS name", fix: instance)
      else requested(name, except:) || held(name)
      end
    end

    # A public hostname: a tunnel's route, or what a service is opened at. except: a change that doesn't count, by its id.
    def published(name, except: nil)
      InstanceService.where(state: "generated").order(:tenant, :name).each do |row|
        role = role_with(row.services, name) or next
        return Use.new(words: "#{name} is #{role == ServiceCatalog::TUNNEL ? 'a public hostname' : "#{title(role)}'s public hostname"} on #{row.name}", fix: Instance.current.find_by(tenant: row.tenant, name: row.name))
      end
      change = ChangeRequest.holding.where.not(id: except).where(kind: %w[services request]).order(:id).find { |found| services_of(found).any? { role_with(_1, name) } }
      Use.new(words: "#{name} is a public hostname in change ##{change.id}", fix: change) if change
    end

    # An instance's that is requested and not made yet. One asked for before HOSTNAME-FIELD has its -vm.
    def requested(name, except: nil)
      change = ChangeRequest.holding.where(kind: "request").where.not(id: except).order(:id).find { |found| found.files.first.to_h["write"].then { |write| write && Generated::InstanceFile.full_dns_name(write) == name } }
      Use.new(words: "#{name} is #{change.instance_name}'s DNS name, in change ##{change.id}", fix: change) if change
    end

    # Why a request, or a change of services, can't go on with the names it asks for, or nil. They were free when it was
    # made, but one that failed before its merge holds none, so another may have taken them since: asked again when it is
    # planned again and before it is merged. A rename asks for itself (RenameChange#rename_refusal).
    def refusal(change)
      return unless %w[request services].include?(change.kind) && !change.merged?

      if change.kind == "request" && (write = change.files.first["write"])
        holder = VmRequest.name_holder(write["name"], except: change.id)
        return "#{write['name']} is #{holder.is_a?(Instance) ? "an instance in #{holder.tenant_label}" : "used by change ##{holder.id}"} now" if holder

        name = Generated::InstanceFile.full_dns_name(write)
        use = of_instance(name, except: change.id) || published(name, except: change.id) if name
      end
      use ||= new_hostnames(change).lazy.filter_map { of_instance(_1, except: change.id) }.first
      use&.words
    end

    # One of the domains themselves (HOSTNAME-FIELD): its own records are at that name, and it isn't an instance's to have.
    def domain?(name) = Integrations::Cloudflare.zones.to_a.any? { _1.name == name }

    # Each public hostname of an instance's services (an InstanceService) and the instance it leads to: { hostname => name }.
    def targets(row)
      row.services.to_h.values.each_with_object({}) do |inputs, found|
        led = Array(inputs.to_h["routes"]).grep(Hash).to_h { [ _1["hostname"], _1["vm"] ] }
        hostnames(inputs).each { found[_1] = led[_1] || row.name }
      end
    end

    # Every public hostname in an instance's services: { role => inputs }.
    def published_in(services) = services.to_h.values.flat_map { hostnames(_1) }.uniq

    private

    # Those a change adds to what main has.
    def new_hostnames(change)
      now = InstanceService.find_by(tenant: change.root, name: change.instance_name)&.services
      services_of(change).flat_map { published_in(_1) }.uniq - published_in(now)
    end

    def held(name)
      change = ChangeRequest.holding_dns(name) and Use.new(words: change.dns_refusal(name), fix: change)
    end

    def services_of(change) = change.files.filter_map { _1.to_h.dig("services", "services") }

    def role_with(services, name) = services.to_h.find { |_, inputs| hostnames(inputs).include?(name) }&.first

    # A route's hostname, or an input that is one (the catalog's type hostname): no other input's text can be.
    def hostnames(inputs)
      values = inputs.is_a?(Hash) ? inputs.values : []
      (values + Array(inputs.to_h["routes"]).grep(Hash).map { _1["hostname"] }).select { _1.is_a?(String) && ServiceCatalog::HOSTNAME.match?(_1) }
    end

    def title(role)
      StoredCatalog.catalog&.entries&.dig(role)&.title || role
    rescue ServiceCatalog::Invalid
      role
    end
  end
end
