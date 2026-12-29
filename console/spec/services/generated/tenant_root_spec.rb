require "rails_helper"

# A new tenant's own root (TENANT-CREATE, ADR 0023 point 3, FR-2.4): four generated files, each with the header and a
# stable checksum, in the shape terraform fmt leaves alone, the provider lock among them. tf-config/test-tenant-root/example/
# is the same render for a tenant called example, which Infra CI checks with fmt -check and validate.
RSpec.describe Generated::TenantRoot do
  def files(tenant = "web", bucket: "tf-state-example") = described_class.files(tenant:, bucket:)

  def by_name(tenant = "web") = files(tenant).index_by(&:file)

  it "renders backend.tf, providers.tf, variables.tf and the provider lock in tf-config/tenants/<name>/, each with the header and its checksum" do
    expect(files.map(&:path)).to eq(%w[tf-config/tenants/web/backend.tf tf-config/tenants/web/providers.tf tf-config/tenants/web/variables.tf tf-config/tenants/web/.terraform.lock.hcl])
    expect(described_class.paths("web")).to eq(files.map(&:path))
    expect(files.map { Generated::Header.state(_1.content) }).to eq(%i[intact intact intact intact])
    expect(files.map(&:declarations)).to eq([ [], [], [], [] ])
    expect(files.first.name).to eq("web")
    backend, providers, variables = files.first(3).map(&:body)
    expect(backend).to include(%(backend "gcs" {\n    bucket = "tf-state-example"\n    prefix = "tenants/web"\n  }),
                               %(source  = "hashicorp/vsphere"\n      version = "2.12.0"), %(source  = "cloudflare/cloudflare"\n      version = "4.52.8"))
    expect(providers).to include(%(provider "vsphere" {), %(provider "cloudflare" {), %(source = "../../modules/placement"),
                                 %(tenant_port_group = try(var.tenants["web"].interface, null) == null ? null : var.tenants["web"].name))
    expect(variables).to include(%(variable "vsphere_password" {\n  type      = string\n  sensitive = true\n}), %(variable "tenants" {), %(variable "fleet_server_url" {))
    expect(variables).not_to include("cloudflare_zone_id") # the zone is per VM (VM-DNS-ZONE)
    expect(files.map(&:body).join).not_to match(/^\s*(vsphere_server|vsphere_user|vsphere_password|cloudflare_api_token)\s*=\s*"/) # no value for a credential
  end

  # Review of #246: the root's providers are pinned and locked, as the other roots on main lock them. Whichever roots
  # those are: no named one, since the owner deletes tenants' roots through the console (LEGACY-TENANT-DELETE).
  it "locks the providers at the versions and hashes the roots on main commit, with the pins as constraints" do
    lock = ->(text) { text.scan(%r{provider "registry\.terraform\.io/([^"]+)" \{\n\s+version\s+= "([^"]+)"(?:\n\s+constraints = "([^"]+)")?\n\s+hashes = \[\n(.*?)\n\s+\]}m) }
    locked = ->(text) { lock.(text).to_h { |source, version, _, hashes| [ source, [ version, hashes.scan(/"([^"]+)"/).flatten ] ] } }
    ours = lock.(by_name[".terraform.lock.hcl"].body)
    expect(ours.map { _1.first(3) }).to eq([ %w[cloudflare/cloudflare 4.52.8 4.52.8], %w[hashicorp/vsphere 2.12.0 2.12.0] ])
    expect(locked.(by_name[".terraform.lock.hcl"].body)).to eq(described_class::PROVIDERS)
    # host's root, a system root that stays, locks vSphere; every other root on main that locks one of ours locks it alike.
    repo = Rails.root.join("..")
    expect(locked.(repo.join("tf-config/projects/host/.terraform.lock.hcl").read)).to include("hashicorp/vsphere" => described_class::PROVIDERS.fetch("hashicorp/vsphere"))
    repo.glob("tf-config/{projects,tenants}/*/.terraform.lock.hcl").each do |file|
      expect(locked.(file.read).slice(*described_class::PROVIDERS.keys)).to eq(described_class::PROVIDERS.slice(*locked.(file.read).keys)), file.to_s
    end
    expect(Rails.root.join("../.gitignore").read).to include("!tf-config/tenants/*/.terraform.lock.hcl", "!tf-config/test-tenant-root/*/.terraform.lock.hcl")
  end

  it "is stable: the same tenant and bucket give the same bytes, another tenant or bucket other ones" do
    expect(files.map(&:content)).to eq(files.map(&:content))
    expect(files.first(3).map { Generated::Header.digest(_1.body) }).not_to eq(files("api").first(3).map { Generated::Header.digest(_1.body) })
    expect(files(bucket: "other-bucket").first.content).not_to eq(files.first.content)
    expect(files(bucket: "other-bucket").drop(1).map(&:content)).to eq(files.drop(1).map(&:content))
  end

  # Legacy roots' files are hand-written: the generated ones declare what each declares, as a legacy root's after
  # VM-DNS-ZONE and TENANT-CREATE's hand edit, and the tenants variable a new root reads. The list is written here, and
  # each legacy root still on main, whichever those are, is held to it.
  it "declares the variables a legacy root does, and the tenants variable" do
    declared = ->(text) { text.scan(/^variable "([a-z_]+)"/).flatten.sort }
    vm_root = %w[admin_ssh_public_keys admin_user cloudflare_api_token fleet_agent_version fleet_server_url vsphere_allow_unverified_ssl vsphere_password vsphere_server vsphere_user]
    expect(declared.(by_name["variables.tf"].body)).to eq((vm_root + [ "tenants" ]).sort)
    legacy = Rails.root.join("../tf-config/projects").glob("*/variables.tf").reject { %w[network host].include?(_1.dirname.basename.to_s) }
    legacy.each { expect(declared.(_1.read) - [ "tenants" ]).to eq(vm_root), _1.to_s }
    expect(by_name["variables.tf"].body[/variable "tenants" \{.*?\n\}/m]).to include("name      = string", "interface = optional(string)")
    expect(Rails.root.join("../tf-config/projects/network/variables.tf").read).to include(%(variable "tenants" {))
  end

  it "matches the rendered copy Infra CI checks with terraform fmt and validate (tf-config/test-tenant-root/example)" do
    fixture = Rails.root.join("../tf-config/test-tenant-root/example")
    expect(fixture.children.map { _1.basename.to_s }.sort).to eq(described_class::FILES.sort)
    files("example").each do |file|
      expect(fixture.join(file.file).read).to eq(file.content), "#{file.file} differs: render it again with " \
                                                                 "bin/rails runner 'Generated::TenantRoot.files(tenant: \"example\", bucket: \"tf-state-example\").each { File.write(\"../tf-config/test-tenant-root/example/\#{_1.file}\", _1.content) }'"
    end
    expect(Rails.root.join("../.github/actions/terraform/action.yml").read).to include("tf-config/test-tenant-root/*/")
  end

  # A tenant with rails of its own (RAILS-CREATE, ADR 0026).
  it "gives each rail its port group by name, never by a loop, in the copy Infra CI checks (tf-config/test-tenant-root/rails)" do
    entries = described_class.entries(tenant: "rails", bucket: "tf-state-example", rails: %w[public protected private])
    fixture = Rails.root.join("../tf-config/test-tenant-root/rails")
    expect(fixture.children.map { _1.basename.to_s }.sort).to eq(described_class::FILES.sort)
    entries.each { |entry| described_class::File.new(**entry["tenant_root"].symbolize_keys).then { |file| expect(fixture.join(file.file).read).to eq(file.content), file.file } }
    providers = fixture.join("providers.tf").read
    expect(providers.scan(/var\.tenants\["([^"]+)"\]/).flatten.uniq).to eq(%w[rails/public rails/protected rails/private])
    expect(providers.scan(/var\.tenants\b(?!\[)/)).to be_empty
    expect { described_class::File.new(tenant: "web", file: "backend.tf", bucket: "tf-state-example", rails: %w[public]) }.to raise_error(ArgumentError, /only providers\.tf/)
    [ [], %w[private public], %w[dmz] ].each { |rails| expect { described_class::File.new(tenant: "web", file: "providers.tf", bucket: "tf-state-example", rails:) }.to raise_error(ArgumentError, /each once/) }
  end

  it "keeps the one port group a tenant had beside those of the rails added to it (tf-config/test-tenant-root/added)" do
    fixture = Rails.root.join("../tf-config/test-tenant-root/added")
    entries = described_class.entries(tenant: "added", bucket: "tf-state-example", rails: %w[public private], first: true)
    entries.each { |entry| described_class::File.new(**entry["tenant_root"].symbolize_keys).then { |file| expect(fixture.join(file.file).read).to eq(file.content), file.file } }
    expect(fixture.join("providers.tf").read.scan(/var\.tenants\["([^"]+)"\]/).flatten.uniq).to eq(%w[added added/public added/private])
  end

  it "refuses a name that isn't a new tenant's, a file that isn't a root's, and a bucket that isn't one" do
    expect { described_class::File.new(tenant: "legacy/fleet", file: "backend.tf", bucket: "b-ucket") }.to raise_error(ArgumentError, /isn't a new tenant's name/)
    expect { described_class::File.new(tenant: "web", file: "main.tf", bucket: "b-ucket") }.to raise_error(ArgumentError, /isn't a tenant root's file/)
    expect { described_class::File.new(tenant: "web", file: "backend.tf", bucket: "Bad Bucket") }.to raise_error(ArgumentError, "the state bucket must be a bucket name")
    expect(described_class::PATH.match("tf-config/tenants/web/providers.tf").named_captures).to eq("root" => "tf-config/tenants/web", "name" => "web", "file" => "providers.tf")
    expect(described_class::PATH.match?("tf-config/tenants/web/.terraform.lock.hcl")).to be(true)
    expect(described_class::PATH.match?("tf-config/tenants/web/other.hcl")).to be(false)
    expect(described_class::PATH.match?("tf-config/projects/fleet/providers.tf")).to be(false)
  end
end
