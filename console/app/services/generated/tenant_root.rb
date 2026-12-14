module Generated
  # A new tenant's own Terraform root (TENANT-CREATE, ADR 0023 point 3, FR-2.4): tf-config/tenants/<name>/, generated and
  # empty, written by its first change (or by Write its root, for a tenant made before TENANT-CREATE). Three files, each
  # with the header and checksum, so the root has no hand-written file (ADR 0004):
  #
  # - backend.tf: the state bucket the integration names, prefix tenants/<name>;
  # - providers.tf: vSphere and Cloudflare, as a legacy root's, and modules/placement with the tenant's port group from
  #   the tenants file (var.tenants["<name>"]) once its interface is set;
  # - variables.tf: as a legacy root's after VM-DNS-ZONE (no cloudflare_zone_id), and the tenants variable.
  #
  # Its VMs' instance files go beside them (Request VM). terraform fmt leaves each file unchanged: Infra CI checks a
  # rendered copy, tf-config/test-tenant-root/example/ (as deep as tf-config/tenants/<name>/, so ../../modules resolves),
  # which a spec keeps equal to what this renders.
  class TenantRoot
    FILES = %w[backend.tf providers.tf variables.tf].freeze
    # A root file's path: tf-config/tenants/<name>/<file>.
    PATH = %r{\A(?<root>tf-config/tenants/(?<name>[a-z][a-z0-9-]{0,23}))/(?<file>backend|providers|variables)\.tf\z}

    # The three files of tenant's root (a new tenant's key), in the bucket the state bucket integration names.
    def self.files(tenant:, bucket:) = FILES.map { File.new(tenant:, file: _1, bucket:) }

    # The three paths of a new tenant's root.
    def self.paths(tenant) = FILES.map { "#{Tenants::Roots.path(tenant)}/#{_1}" }

    # One of the three files. tenant: a new tenant's key (its name). bucket: the state bucket's name, for backend.tf.
    class File
      attr_reader :tenant, :file, :bucket

      def initialize(tenant:, file:, bucket:)
        raise ArgumentError, "#{tenant.to_s.first(64).inspect} isn't a new tenant's name" unless Tenants::Roots::NAME.match?(tenant.to_s)
        raise ArgumentError, "#{file.to_s.first(32).inspect} isn't a tenant root's file" unless FILES.include?(file)
        raise ArgumentError, "the state bucket must be a bucket name" unless Integrations::Catalog::BUCKET.match?(bucket.to_s)

        @tenant = tenant
        @file = file
        @bucket = bucket
      end

      def path = "#{Tenants::Roots.path(tenant)}/#{file}"

      # The tenant's name, as the writer names what a file is for.
      def name = tenant

      # Declares nothing an instance file could (the writer checks instance files' modules and outputs against the
      # root's other files, not these).
      def declarations = []

      def content = Header.wrap(body)

      def body = send(:"#{file.delete_suffix('.tf')}_body")

      private

      def backend_body
        <<~HCL
          # Tenant #{tenant}'s own root (TENANT-CREATE, ADR 0023 point 3): its state in the state bucket under tenants/#{tenant}.
          terraform {
            backend "gcs" {
              bucket = #{bucket.to_json}
              prefix = #{"tenants/#{tenant}".to_json}
            }

            required_providers {
              vsphere = {
                source = "hashicorp/vsphere"
              }
              cloudflare = {
                source  = "cloudflare/cloudflare"
                version = "~> 4.0"
              }
            }
          }
        HCL
      end

      def providers_body
        <<~HCL
          provider "vsphere" {
            vsphere_server       = var.vsphere_server
            user                 = var.vsphere_user
            password             = var.vsphere_password
            allow_unverified_ssl = var.vsphere_allow_unverified_ssl
            api_timeout          = 10
          }

          provider "cloudflare" {
            api_token = var.cloudflare_api_token
          }

          module "placement" {
            source = "../../modules/placement"

            # Tenant #{tenant}'s port group, from the tenants file once its interface is assigned: its VMs use tenant_network_id.
            tenant_port_group = try(var.tenants[#{tenant.to_json}].interface, null) == null ? null : var.tenants[#{tenant.to_json}].name
          }
        HCL
      end

      def variables_body
        <<~HCL
          # Plain values come from tf-config/shared.tfvars and the tenants file, credentials from the console's worker or, by
          # hand, the ignored terraform.tfvars, both through bin/tf (ADR 0012, see README).

          variable "vsphere_server" {
            type      = string
            sensitive = true
          }

          variable "vsphere_user" {
            type      = string
            sensitive = true
          }

          variable "vsphere_password" {
            type      = string
            sensitive = true
          }

          variable "cloudflare_api_token" {
            type      = string
            sensitive = true
          }

          variable "vsphere_allow_unverified_ssl" {
            description = "Skip checking the ESXi host's certificate. True for hand runs; the console's worker always sets false and trusts the pinned certificate instead (ADR 0012)."
            type        = bool
            default     = true
          }

          # For VMs the console requests (P2-REQUEST): their generated instance files call modules/cloud-init with these.
          # Values come from shared.tfvars (ADR 0012).
          variable "admin_user" {
            type    = string
            default = "engineer"
          }

          variable "admin_ssh_public_keys" {
            type    = list(string)
            default = []
          }

          variable "fleet_agent_version" {
            description = "Bare version, as 0.1.1. Checked by modules/cloud-init."
            type        = string
            default     = null
          }

          variable "fleet_server_url" {
            type    = string
            default = "https://fleet-vm.hostilecity.net"
          }

          # Tenants (ADR 0021, ADR 0023), from tf-config/generated/tenants.tfvars: this tenant's port group, by name.
          variable "tenants" {
            description = "New tenants by name; only the name and interface are read here."
            type = map(object({
              name      = string
              interface = optional(string)
            }))
            default = {}
          }
        HCL
      end
    end
  end
end
