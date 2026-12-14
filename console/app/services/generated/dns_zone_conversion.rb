module Generated
  # The one-off conversion of VM-DNS-ZONE (ADR 0023 point 6), run by bin/rails tenants:convert_dns_zone on a checkout:
  #
  # - every current instance file in a VM root (each tenant's whose root is written: Tenants::Roots.vm) rendered again with the console's generator from its last values plus
  #   dns_zone, so each file names its zone in place of var.cloudflare_zone_id and its checksum is the console's;
  # - every change recorded with an instance file's values (ChangeRequest#files' write) and every instance's recorded
  #   file values (Instance#file_values) given the zone where they have none, so old changes render the converted form
  #   and resizes and moves can use them at once. Idempotent: values that have a zone keep it.
  #
  # The zone's name: the one Cloudflare gave for the ID in tf-config/shared.tfvars, as the integration's last passing
  # check recorded it (Integrations::Cloudflare: the web app reads no credential). Once that ID is gone (after the merge),
  # the one zone every converted instance file names. A file is written only if it is exactly what the console would
  # have written from those values before (so nothing but its zone line changes), and nothing is written unless every
  # file can be.
  class DnsZoneConversion
    class Refused < StandardError; end

    Result = Data.define(:zone, :written, :changes, :instances)

    ZONE_ID = /^\s*cloudflare_zone_id\s*=\s*"(\h{32})"\s*$/
    ZONE_LINE = /^  dns_zone\s+= "([^"]+)"$/

    def initialize(root:)
      @root = Pathname(root)
    end

    # Raises Refused, writing nothing, when any file can't be converted.
    def call
      raise Refused, "#{@root} has no tf-config/: pass ROOT=<a checkout of op-works> (the console's image holds none)" unless @root.join("tf-config").directory?

      zone = zone_name
      planned = files.map { |path| [ path, rendered(path, zone) ] }
      planned.reject! { |path, file| path.read == file.content }
      planned.each { |path, file| path.write(file.content) }
      changes, instances = backfill(zone)
      Result.new(zone:, written: planned.map { |path, _| relative(path) }, changes:, instances:)
    end

    private

    def zone_name
      shared = @root.join("tf-config/shared.tfvars")
      id = shared.file? && shared.read[ZONE_ID, 1]
      return named_in_files unless id

      zone = Integrations::Cloudflare.zones&.find { _1.id == id }
      raise Refused, "The Cloudflare integration's last passing check didn't reach zone #{id}: test it in Settings, Integrations, then run this again" unless zone

      zone.name
    end

    # After the conversion merged: the zone every instance file names, when they all name the same one.
    def named_in_files
      zones = files.map { _1.read[ZONE_LINE, 1] }.uniq
      return zones.first if zones.size == 1 && zones.first

      raise Refused, "tf-config/shared.tfvars names no cloudflare_zone_id, and the instance files don't all name one zone: run this on a checkout from before the conversion"
    end

    def files = Tenants::Roots.vm.flat_map { |key| @root.join(Tenants::Roots.path(key)).glob("instance_*.tf").sort }

    # The file rendered with the zone, checked against the file on disk: already converted, or the console's file from the
    # same values before the zone was named.
    def rendered(path, zone)
      tenant = Tenants::Roots.key_at(relative(path.dirname))
      name = path.basename(".tf").to_s.delete_prefix("instance_")
      raise Refused, "#{relative(path)} is a symlink: not writing through it" if path.symlink?

      instance = Instance.current.find_by(tenant:, name:)
      values = instance && ChangeRequest.last_generated_values(instance)
      raise Refused, "#{relative(path)} has no values the console generated it from: convert it by hand, or plan #{Tenants::Roots.label(tenant)} first" unless values

      values = values.symbolize_keys.merge(tenant:)
      file = InstanceFile.new(**values, dns_zone: values[:dns_zone] || zone)
      existing = path.read
      return file if existing == file.content || Header.wraps?(existing, InstanceFile.new(**values.except(:dns_zone)).body)

      raise Refused, "#{relative(path)} isn't the file the console generated from its last values: not converting it"
    end

    # The zone into every recorded value set without one. Returns how many changes and instances it gave it to.
    def backfill(zone)
      ChangeRequest.transaction do
        changes = ChangeRequest.find_each.count do |change|
          next false unless change.files.any? { _1["write"].is_a?(Hash) && !_1["write"].key?("dns_zone") }

          change.update_columns(files: change.files.map { _1["write"].is_a?(Hash) ? _1.merge("write" => { "dns_zone" => zone }.merge(_1["write"])) : _1 })
        end
        instances = Instance.where.not(file_values: nil).find_each.count do |instance|
          !instance.file_values.key?("dns_zone") && instance.update_columns(file_values: instance.file_values.merge("dns_zone" => zone))
        end
        [ changes, instances ]
      end
    end

    def relative(path) = path.relative_path_from(@root).to_s
  end
end
