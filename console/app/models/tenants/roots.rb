module Tenants
  # The Terraform roots the console runs (ADR 0010, ADR 0023 point 1): each tenant's, from its tenants row, and the two
  # system roots, network (OPNsense's rules, ADR 0016) and host (tenants' port groups, ADR 0021 section 6), which hold
  # no VMs and are no tenant's.
  #
  # A root is named by its key: a tenant's (fleet for a new tenant, legacy/fleet for a legacy one) or a system root's.
  # Its folder and state prefix follow from the key alone, as the tenants table's own checks have it: a legacy tenant at
  # tf-config/projects/<name> (state projects/<name>, unchanged by the rename), a new one at tf-config/tenants/<name>, and
  # the system roots at tf-config/projects/network and tf-config/projects/host.
  module Roots
    NETWORK = "network".freeze
    HOST = "host".freeze
    SYSTEM = [ NETWORK, HOST ].freeze
    LEGACY = "legacy/".freeze
    # A tenant's name: lower case, digits and hyphens, starting with a letter, at most 24 (ADR 0023 point 3). Names
    # become t_<name> in OPNsense and ESXi, unique once a hyphen is an underscore.
    NAME = /\A[a-z][a-z0-9-]{0,23}\z/
    # A tenant's key: its name, or legacy/<name> for a legacy tenant.
    KEY = %r{\A(?:legacy/)?[a-z][a-z0-9-]{0,23}\z}
    PATH = %r{\Atf-config/(?<kind>projects|tenants)/(?<name>[a-z][a-z0-9-]{0,23})\z}

    module_function

    # Current tenants' keys whose root is written, so has a folder to plan (every legacy tenant's): the roots VMs live in.
    # Not a new tenant being deleted: its deletion's last change deletes the root's files, after which a refresh plan of
    # it would fail, and nothing can go into it meanwhile (its deletion is refused while anything is in it or on its way).
    def vm = Tenant.current.where(root_written: true).where("legacy OR state <> 'deleting'").order(:key).pluck(:key)

    # Those left out of vm for being deleted, while their root's files are there. Nothing goes into one, but a volume that a
    # retired instance left in it can be deleted (volume_delete), or its deletion could never end: its state must be empty.
    def deleting = Tenant.current.networked.where(root_written: true, state: "deleting").order(:key).pluck(:key)

    # The roots that a refresh plans: vm, and one being deleted while a volume is known in it, so that the volume's going is seen.
    def refreshed = (vm + (deleting & Volume.current.distinct.pluck(:tenant))).sort

    # Every current tenant's key, root written or not.
    def tenants = Tenant.current.order(:key).pluck(:key)

    def terraform = [ *vm, *deleting, *SYSTEM ].freeze

    def network?(key) = key == NETWORK

    def host?(key) = key == HOST

    def system?(key) = SYSTEM.include?(key)

    # A root with no VMs in it: nothing to record as instances or services after a plan.
    def without_vms?(key) = system?(key)

    # The roots that read the generated tenants file (tf-config/generated/tenants.tfvars): the host root and the network
    # project, which make tenants from it, and new tenants' roots, which find their own port group in it. Legacy roots
    # stopped reading it with TENANT-CREATE's hand edit (ADR 0023 point 1).
    def reads_tenants?(key) = system?(key) || (KEY.match?(key.to_s) && !legacy?(key))

    # Whether a root's variables.tf still declares the tenants variable: a legacy root keeping the lookup while a mapped
    # ADR 0021 tenant's VMs are in it (ADR 0023 point 1's exception), which tf-config/bin/tf passes the file to as well.
    def declares_tenants?(file) = file.file? && file.read.match?(/^variable "tenants"/)

    # Whether a root's providers.tf text passes tenant name's port group (var.tenants["<name>"]): a legacy root keeping
    # the lookup for a mapped ADR 0021 tenant (ADR 0023 point 1's exception).
    def passes_port_group?(text, name) = text.match?(/var\.tenants\[\s*"#{Regexp.escape(name)}"\s*\]/)

    def legacy?(key) = key.to_s.start_with?(LEGACY)

    # The tenant's name in a key: fleet in legacy/fleet.
    def name_of(key) = key.to_s.delete_prefix(LEGACY)

    def key_for(name, legacy:) = legacy ? "#{LEGACY}#{name}" : name.to_s

    # The root's folder in the repository, from its key alone; ArgumentError for anything that isn't a root's key.
    def path(key)
      key = key.to_s
      return "tf-config/projects/#{key}" if system?(key)
      raise ArgumentError, "#{key.first(64).inspect} isn't a tenant's key" unless KEY.match?(key)

      legacy?(key) ? "tf-config/projects/#{name_of(key)}" : "tf-config/tenants/#{key}"
    end

    # Its state prefix in the bucket.
    def state_prefix(key) = path(key).delete_prefix("tf-config/")

    # The key of the root at path (a folder, as path gives it), or nil.
    def key_at(path)
      match = PATH.match(path.to_s) or return nil
      return match[:name] if match[:kind] == "projects" && system?(match[:name])

      key_for(match[:name], legacy: match[:kind] == "projects")
    end

    # Its lock key (Runs::TerraformLock): the root's path, so a new and a legacy tenant of one name never share one.
    def lock_key(key) = "terraform:#{path(key)}"

    # How a root shows in words: a tenant's name with (Legacy), or the system root's own name.
    def label(key) = legacy?(key) ? "#{name_of(key)} (Legacy)" : key.to_s
  end
end
