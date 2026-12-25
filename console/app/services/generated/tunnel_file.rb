module Generated
  # One Cloudflare Tunnel and its routes' DNS records (CLOUDFLARE-TUNNEL-SERVICE, ADR 0004; owner, 2026-12-17):
  # <the tunnel instance's tenant root>/instance_<name>.tunnel.tf, beside its services file, a call to
  # modules/cloudflare_tunnel with the routes' hostnames (only the Cloudflare side: where each one goes is cloudflared's
  # configuration, from the services file) and the tunnel's credential as a sensitive root output, which only the worker
  # reads. An instance_ file, so within what ADR 0004 lets the console write. terraform fmt leaves it unchanged: Infra CI
  # checks a rendered copy, tf-config/test-tunnel/example/, which a spec keeps equal to what this renders.
  class TunnelFile
    PATH = %r{\A(?<root>tf-config/(?:projects|tenants)/[a-z][a-z0-9-]{0,23})/instance_(?<name>[a-z][a-z0-9-]{0,61}[a-z0-9])\.tunnel\.tf\z}
    # A Cloudflare account's ID, as the Cloudflare check records it.
    ACCOUNT = /\A\h{32}\z/
    ZONE = /\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z/

    # Cloudflare's import ID for a record: <zone id>/<record id>.
    RECORD_ID = MoveFiles::RECORD_ID

    attr_reader :tenant, :name, :tunnel_name, :account_id, :dns_zone, :routes

    def self.path_for(tenant, name) = "#{Tenants::Roots.path(tenant)}/instance_#{name}.tunnel.tf"

    # A record taken over from another tunnel (TUNNEL-ROUTE-TAKEOVER) is a resource of the root's own, by its hostname, not
    # one of the module's: the import gives it Cloudflare's short name, which the module's records don't have (another name
    # would replace it), and a resource of its own can be let go without deleting it, which one of a for_each can't.
    # A hostname has no underscore, so the address says it both ways.
    RECORD = /\Acloudflare_record\.route_(?<host>[a-z0-9_-]{1,253})\z/

    def self.record_name(hostname) = "route_#{hostname.tr('.', '_')}"

    def self.record_address(hostname) = "cloudflare_record.#{record_name(hostname)}"

    # The hostname of a taken-over record's address, or nil for any other address.
    def self.hostname_at(address) = RECORD.match(address.to_s)&.[](:host)&.tr("_", ".")

    # tenant: its tenant's key; name: the tunnel instance's. tunnel_name: the tunnel's name in Cloudflare. routes: the
    # routes' hostnames, each in dns_zone. moved_from: the instance's name before a rename (INSTANCE-RENAME, Moved).
    # takeovers: { hostname => its record's import ID }, of the routes whose record was there before. let_go: hostnames whose
    # taken-over record the root stops managing and leaves as it is.
    def initialize(tenant:, name:, tunnel_name:, account_id:, dns_zone:, routes: [], takeovers: {}, let_go: [], moved_from: nil)
      raise ArgumentError, "unknown tenant #{tenant.to_s.first(64).inspect}" unless Tenants::Roots.vm.include?(tenant)
      raise ArgumentError, "name must be a lowercase DNS label" unless InstanceFile::NAME.match?(name.to_s)
      raise ArgumentError, "the tunnel's name must be a lowercase name" unless ServiceCatalog::LABEL.match?(tunnel_name.to_s)
      raise ArgumentError, "the account ID must be Cloudflare's, 32 hexadecimal characters" unless ACCOUNT.match?(account_id.to_s)
      raise ArgumentError, "the DNS zone must be a zone's name, such as hostilecity.net" unless ZONE.match?(dns_zone.to_s)

      routes = Array(routes).map(&:to_s).uniq.sort
      outside = routes.reject { ServiceCatalog::HOSTNAME.match?(_1) && _1.end_with?(".#{dns_zone}") }
      raise ArgumentError, "#{outside.first.first(80)} isn't a hostname in #{dns_zone}" if outside.any?

      raise ArgumentError, "a record taken over needs a route and Cloudflare's IDs" unless takeovers.all? { |host, id| routes.include?(host) && RECORD_ID.match?(id.to_s) }
      raise ArgumentError, "a record let go must be a hostname in #{dns_zone} without a route" unless let_go.all? { ServiceCatalog::HOSTNAME.match?(_1) && _1.end_with?(".#{dns_zone}") && routes.exclude?(_1) }

      raise ArgumentError, "moved_from must be another instance's name" unless moved_from.nil? || (InstanceFile::NAME.match?(moved_from.to_s) && moved_from != name)

      @tenant = tenant
      @name = name
      @moved_from = moved_from
      @tunnel_name = tunnel_name
      @account_id = account_id.downcase
      @dns_zone = dns_zone
      @routes = routes
      @takeovers = takeovers.sort.to_h
      @let_go = let_go.sort
    end

    def path = self.class.path_for(tenant, name)

    def module_name = "tunnel_#{name}"

    def output_name = "tunnel_#{name}_credential"

    # The module and the output it declares: the writer refuses another file of the root declaring either.
    def declarations = [ [ "module", module_name ], [ "output", output_name ], *@takeovers.keys.map { [ "resource", %(cloudflare_record" "#{self.class.record_name(_1)}) ] } ]

    def content = Header.wrap(body)

    def body
      <<~HCL + records + (@moved_from ? Moved.block("tunnel_#{@moved_from}", module_name) : "")
        module "#{module_name}" {
          source = "../../modules/cloudflare_tunnel"

          account_id = "#{account_id}"
          name       = "#{tunnel_name}"
          dns_zone   = "#{dns_zone}"
          routes     = [#{(routes - @takeovers.keys).map { "\"#{_1}\"" }.join(', ')}]
        }

        # The tunnel's credential: only the worker reads it, for the Ansible run that writes it on #{name} (never logged).
        output "#{output_name}" {
          value     = module.#{module_name}.credential
          sensitive = true
        }
      HCL
    end

    private

    def records = @takeovers.map { |host, id| taken_over(host, id) }.join + @let_go.map { let_go(_1) }.join

    # The import block stays as long as the route: Terraform does nothing for one whose resource it has already. The record's
    # comment and tags in Cloudflare stay what they are: without ignore_changes, the update would clear them.
    def taken_over(host, id)
      <<~HCL.prepend("\n")
        # #{host}'s DNS record was there before its route here: Terraform imports it and changes its target in place.
        import {
          to = #{self.class.record_address(host)}
          id = "#{id}"
        }

        resource "cloudflare_record" "#{self.class.record_name(host)}" {
          zone_id = "#{id.split('/').first}"
          name    = "#{host.delete_suffix(".#{dns_zone}")}"
          content = "${module.#{module_name}.tunnel_id}.cfargotunnel.com"
          type    = "CNAME"
          proxied = true
          ttl     = 1

          lifecycle {
            ignore_changes = [comment, tags]
          }
        }
      HCL
    end

    # The file's next write leaves it out.
    def let_go(host)
      <<~HCL.prepend("\n")
        # #{host}'s DNS record points to another tunnel: Terraform stops managing it and leaves it as it is.
        removed {
          from = #{self.class.record_address(host)}

          lifecycle {
            destroy = false
          }
        }
      HCL
    end
  end
end
