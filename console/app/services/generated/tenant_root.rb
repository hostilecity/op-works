module Generated
  # A new tenant's own Terraform root (TENANT-CREATE, ADR 0023 point 3, FR-2.4): tf-config/tenants/<name>/, generated and
  # empty, written by its first change (or by Write its root, for a tenant made before TENANT-CREATE). Four files, each
  # with the header and checksum, so the root has no hand-written file (ADR 0004):
  #
  # - backend.tf: the state bucket the integration names, prefix tenants/<name>;
  # - providers.tf: vSphere and Cloudflare, as a legacy root's, and modules/placement with the tenant's port group from
  #   the tenants file (var.tenants["<name>"]) once its interface is set;
  # - variables.tf: as a legacy root's after VM-DNS-ZONE (no cloudflare_zone_id), and the tenants variable;
  # - .terraform.lock.hcl: the provider lock the legacy roots commit (ADR 0012), vSphere and Cloudflare at the same
  #   versions and hashes (PROVIDERS, which a spec keeps equal to tf-config/projects/fleet's lock), so the worker and a
  #   laptop install exactly those. required_providers pins the same versions, so terraform init leaves it as it is.
  #
  # Its VMs' instance files go beside them (Request VM). terraform fmt leaves each file unchanged: Infra CI checks a
  # rendered copy, tf-config/test-tenant-root/example/ (as deep as tf-config/tenants/<name>/, so ../../modules resolves),
  # which a spec keeps equal to what this renders.
  class TenantRoot
    FILES = %w[backend.tf providers.tf variables.tf .terraform.lock.hcl].freeze
    # A root file's path: tf-config/tenants/<name>/<file>.
    PATH = %r{\A(?<root>tf-config/tenants/(?<name>[a-z][a-z0-9-]{0,23}))/(?<file>backend\.tf|providers\.tf|variables\.tf|\.terraform\.lock\.hcl)\z}
    # The providers every VM root uses, as the legacy roots' committed lock has them: source => [version, hashes].
    PROVIDERS = {
      "cloudflare/cloudflare" => [ "4.52.8", %w[
        h1:BGRNOzo8NUgbx5RwpWkWmr38f/s3txb7mzQhqfM5blI= h1:EEXRMdC8bPlpLuOU8u+dE8mFJe3BpquFdH6vXcKseY4=
        zh:08b305329a680a9213b2d8e642fbce7e4d97a524b1d2cef59e190ba9d678c477 zh:47975bd711ee18a46e589822171fa87474a552b332bfc8dea8fd1a64504eed8d
        zh:5640d0d226bbafff3395542456c29feb942ca9c55ac01b4245a34c0590a33363 zh:5b0ad839fafba938c60a95d6b4a865843643591e97573ed2b9c4af3754064f74
        zh:890df766e9b839623b1f0437355032a3c006226a6c200cd911e15ee1a9014e9f zh:93a9bc1139f5c02a44fdbf51fb2ce0891e2a42033b66febb928ccf72e870408f
        zh:977f75cdf365686aa16ae02dcc0fc1769bae6f86be6e165393756c940bfb4af0 zh:9afcda2660b3dc6ee6329acea532a719225bd1f6cf46f695feb2d77160847c1b
        zh:9e3da67b1b05b03d1f0c18b8677edf3797815b5dd49629f10eb2f457dccbed30 zh:b8d7da230f5266367c1b6b1cf31aa39087e231a87d55b71bb9d5c854ca1fcfe6
        zh:cc96e7cd7350456b7a11a53d1c76c73a542de8359f9750f637ff865e8e77be91 zh:da1f58d067def243047bb7178cb197e2b9c3a791a9eb380ad92b73290615ae29
        zh:ed5f3e1f59a338bcdce0a2537a8a2f299cfe18c168626799b2a9c97af3d8d3cb zh:f16cc31f73a58a26ffe2d93223eddb7c340623a4e2ef38c6091766fd611e3e11
      ].freeze ],
      "hashicorp/vsphere" => [ "2.12.0", %w[
        h1:WqZLjrDFhrpS0Y0IdSrKGNE/iuJf3l38K8Wz+ZRlJLE= h1:iZUn6EuzVhYaNvWKBfCAlaFleSKWVCSj/pLnr/ACwM4=
        zh:02eee1071636834570106f70df904807e4d5cff2cf378c9e1dcfbebbeef4411b zh:0ea4ed072d6b9bd8517a1b5c1b06ec05fac6293376c94a9b4625a41ca0626117
        zh:0fa82a384b25a58b65523e0ea4768fa1212b1f5cfc0c9379d31162454fedcc9d zh:23cede3a4cb8080662dc0416f2ea6b43e6ca0907c3af0ddae544df923b878080
        zh:2fd2e293115fe4a3ca5f3df051ef852315d5eada304ffa8caaa11d95d15f2ab0 zh:532577c8897109a23eb768d23479870ccc353987b9bf28fd6532c1adc2878743
        zh:a575a9d5e0b08866fe78da9bf50afee29a3278a0f7e0c269f0626e4a4d25bba1 zh:c7461658ae2d81881e84a37b6e1c69b05fcee1110fac0b57ebf7ea1a0f5406f2
        zh:d9af3f73391a02d8c1d0e7a0f7da72afff8d49445da8c98bf6e63ad799c5dbc9 zh:deeed7463f1f532bb3edf70c786c8e3eca0b255cb1c74bcf69a5978d4757ed2c
        zh:ed21ac2b742326098818876125c3a8177b76ae01ce82a88238b786c8020ef151 zh:f4ff28277d68956d1adc94c5d6fbc109f4a389e8ebb707d24b99ab3113235428
      ].freeze ]
    }.freeze

    # What a change records of each of the four, for a tenant with rails of its own by their postures (File).
    def self.entries(tenant:, bucket:, rails: nil, first: false)
      FILES.map { |file| { "tenant_root" => { "tenant" => tenant, "file" => file, "bucket" => bucket, **(rails && file == "providers.tf" ? { "rails" => rails, **(first ? { "first" => true } : {}) } : {}) } } }
    end

    # The one of them that names its rails, as they are now, or without the one that goes (RailAddition, RailDrop).
    def self.rails_entry(tenant:, bucket:, except: nil) = [ { "tenant_root" => { "tenant" => tenant.key, "file" => "providers.tf", "bucket" => bucket, **tenant.root_rails(except:).stringify_keys } } ]

    # The four files of tenant's root (a new tenant's key), in the bucket the state bucket integration names.
    def self.files(tenant:, bucket:) = FILES.map { File.new(tenant:, file: _1, bucket:) }

    # The four paths of a new tenant's root.
    def self.paths(tenant) = FILES.map { "#{Tenants::Roots.path(tenant)}/#{_1}" }

    # One of the four files. tenant: a new tenant's key (its name). bucket: the state bucket's name, for backend.tf.
    #
    # access: variables.tf with Cloudflare Access's three variables too (CLOUDFLARE-ACCESS-SERVICE, ADR 0025), written by
    # the first install of Cloudflare Access in the root and written back without them by the last removal, so a root
    # without it needs no allow lists, by hand or from the worker.
    #
    # rails: providers.tf with each of the tenant's rails (their postures, ADR 0026) in place of its one port group. It names
    # each, never all that are in the tenants file: a plan may stand while another tenant's change (Runs::MainMoved). first:
    # beside the one port group it had before, which its instances' files still name.
    class File
      attr_reader :tenant, :file, :bucket, :access, :rails, :first

      def initialize(tenant:, file:, bucket:, access: false, rails: nil, first: false)
        raise ArgumentError, "#{tenant.to_s.first(64).inspect} isn't a new tenant's name" unless Tenants::Roots::NAME.match?(tenant.to_s)
        raise ArgumentError, "#{file.to_s.first(32).inspect} isn't a tenant root's file" unless FILES.include?(file)
        raise ArgumentError, "the state bucket must be a bucket name" unless Integrations::Catalog::BUCKET.match?(bucket.to_s)
        raise ArgumentError, "only variables.tf has Cloudflare Access's variables" if access && file != "variables.tf"

        @tenant = tenant
        @file = file
        @bucket = bucket
        raise ArgumentError, "only providers.tf has the tenant's rails, each once" unless rails.nil? || (file == "providers.tf" && rails.any? && rails == Tenants::POSTURES & rails)

        @access = access == true
        @rails = rails
        @first = first == true
      end

      def path = "#{Tenants::Roots.path(tenant)}/#{file}"

      # The tenant's name, as the writer names what a file is for.
      def name = tenant

      # Declares nothing an instance file could (the writer checks instance files' modules and outputs against the
      # root's other files, not these).
      def declarations = []

      def content = Header.wrap(body)

      def body = send(:"#{file.delete_prefix('.terraform.').delete_suffix('.tf').delete_suffix('.hcl')}_body")

      private

      def backend_body
        <<~HCL
          # Tenant #{tenant}'s own root (TENANT-CREATE, ADR 0023 point 3): its state in the state bucket under tenants/#{tenant}.
          terraform {
            backend "gcs" {
              bucket = #{bucket.to_json}
              prefix = #{Tenants::Roots.state_prefix(tenant).to_json}
            }

            required_providers {
              vsphere = {
                source  = "hashicorp/vsphere"
                version = #{PROVIDERS.fetch('hashicorp/vsphere').first.to_json}
              }
              cloudflare = {
                source  = "cloudflare/cloudflare"
                version = #{PROVIDERS.fetch('cloudflare/cloudflare').first.to_json}
              }
            }
          }
        HCL
      end

      # As terraform init writes it, with each provider's constraint the exact version required_providers pins.
      def lock_body
        blocks = PROVIDERS.sort.map do |source, (version, hashes)|
          <<~HCL
            provider "registry.terraform.io/#{source}" {
              version     = #{version.to_json}
              constraints = #{version.to_json}
              hashes = [
            #{hashes.map { "    #{_1.to_json}," }.join("\n")}
              ]
            }
          HCL
        end
        "# Provider versions and hashes, as the legacy roots lock them (ADR 0012). terraform init keeps them as they are.\n\n#{blocks.join("\n")}"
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

          #{[ (one_body if first || !rails), (rails_body if rails) ].compact.join("\n").gsub(/^(?=.)/, '  ').rstrip}
          }
        HCL
      end

      def one_body
        <<~HCL
          # Tenant #{tenant}'s port group, from the tenants file once its interface is assigned: its VMs use tenant_network_id.
          tenant_port_group = #{port_group(tenant)}
        HCL
      end

      def rails_body
        width = rails.map(&:length).max
        <<~HCL
          # Each of tenant #{tenant}'s rails' port group, from the tenants file once its interface is assigned: its VMs use rail_network_ids.
          rail_port_groups = {
          #{rails.map { "  #{_1.ljust(width)} = #{port_group("#{tenant}/#{_1}")}" }.join("\n")}
          }
        HCL
      end

      def port_group(key) = "try(var.tenants[#{key.to_json}].interface, null) == null ? null : var.tenants[#{key.to_json}].name"

      def plain_variables_body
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

      def variables_body = access ? "#{plain_variables_body}\n#{ACCESS_VARIABLES}" : plain_variables_body
    end

    # Cloudflare Access's variables (ADR 0025): the account from shared.tfvars, and from the console's worker the One-time
    # PIN login method's ID and the allow lists, which have no default, so a hand run without them fails at plan instead
    # of emptying a list.
    ACCESS_VARIABLES = <<~HCL.freeze
      # Cloudflare Access (CLOUDFLARE-ACCESS-SERVICE, ADR 0025), while an instance here has an access_control file: the
      # account from shared.tfvars; the One-time PIN login method's ID and the allow lists from the console's worker or,
      # by hand, the ignored terraform.tfvars.
      variable "cloudflare_account_id" {
        type = string
      }

      variable "access_otp_idp_id" {
        type = string
      }

      variable "access_allow_lists" {
        description = "Each allow list's email addresses, by name. Never in git (ADR 0025)."
        type        = map(list(string))
        sensitive   = true
      }
    HCL
  end
end
