module Generated
  # The one-off conversion of VM-DNS-ZONE (ADR 0023 point 6): every current instance file in a VM root rendered again with
  # the console's generator from its last values plus dns_zone, so each file names its zone in place of
  # var.cloudflare_zone_id and its checksum is the console's. Run by bin/rails tenants:convert_dns_zone on a checkout,
  # before the roots' cloudflare_zone_id is removed by hand in the same pull request.
  #
  # The zone's name is the one Cloudflare gave for the ID in tf-config/shared.tfvars, as the integration's last passing
  # check recorded it (Integrations::Cloudflare): the web app reads no credential. A file is written only if it is
  # exactly what the console would have written from those values before (so nothing but its zone line changes), and
  # nothing is written unless every file can be.
  class DnsZoneConversion
    class Refused < StandardError; end

    ZONE_ID = /^\s*cloudflare_zone_id\s*=\s*"(\h{32})"\s*$/
    # The line the generator wrote before, at the width the zone's line has now.
    OLD_ARGUMENT = "zone_id".freeze

    def initialize(root:)
      @root = Pathname(root)
    end

    # Returns the paths written, relative to the checkout; raises Refused, writing nothing, when any file can't be.
    def call
      zone = zone_name
      planned = files.map { |path| [ path, rendered(path, zone) ] }
      planned.reject! { |path, file| path.read == file.content }
      planned.each { |path, file| path.write(file.content) }
      planned.map { |path, _| path.relative_path_from(@root).to_s }
    end

    private

    def zone_name
      shared = @root.join("tf-config/shared.tfvars")
      id = shared.file? && shared.read[ZONE_ID, 1]
      raise Refused, "tf-config/shared.tfvars names no cloudflare_zone_id: nothing to convert from" unless id

      zone = Integrations::Cloudflare.zones&.find { _1.id == id }
      raise Refused, "The Cloudflare integration's last passing check didn't reach zone #{id}: test it in Settings, Integrations, then run this again" unless zone

      zone.name
    end

    def files = Projects.vm.flat_map { |project| @root.join("tf-config/projects", project).glob("instance_*.tf").sort }

    # The file rendered with the zone, checked against the file on disk: already converted, or the console's file from the
    # same values before the zone was named.
    def rendered(path, zone)
      project = path.dirname.basename.to_s
      name = path.basename(".tf").to_s.delete_prefix("instance_")
      raise Refused, "#{relative(path)} is a symlink: not writing through it" if path.symlink?

      instance = Instance.current.find_by(project:, name:)
      values = instance && ChangeRequest.last_generated_values(instance)
      raise Refused, "#{relative(path)} has no values the console generated it from: convert it by hand, or plan #{project} first" unless values

      file = InstanceFile.new(**values.symbolize_keys.merge(project:, dns_zone: values["dns_zone"] || zone))
      before = file.body.sub(/^  dns_zone( *)= .*$/) { "  #{OLD_ARGUMENT}#{' ' * (Regexp.last_match(1).length + 1)}= var.cloudflare_zone_id" }
      existing = path.read
      return file if existing == file.content || Header.wraps?(existing, before)

      raise Refused, "#{relative(path)} isn't the file the console generated from its last values: not converting it"
    end

    def relative(path) = path.relative_path_from(@root).to_s
  end
end
