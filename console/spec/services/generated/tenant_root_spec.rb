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

  # Review of #246: the root's providers are pinned and locked, as the legacy roots lock them.
  it "locks the providers at the versions and hashes the legacy roots commit, with the pins as constraints" do
    lock = ->(text) { text.scan(%r{provider "registry\.terraform\.io/([^"]+)" \{\n\s+version\s+= "([^"]+)"(?:\n\s+constraints = "([^"]+)")?\n\s+hashes = \[\n(.*?)\n\s+\]}m) }
    legacy = lock.(Rails.root.join("../tf-config/projects/fleet/.terraform.lock.hcl").read).to_h { |source, version, _, hashes| [ source, [ version, hashes.scan(/"([^"]+)"/).flatten ] ] }
    expect(described_class::PROVIDERS).to eq(legacy)
    ours = lock.(by_name[".terraform.lock.hcl"].body)
    expect(ours.map { _1.first(3) }).to eq([ %w[cloudflare/cloudflare 4.52.8 4.52.8], %w[hashicorp/vsphere 2.12.0 2.12.0] ])
    expect(ours.to_h { [ _1[0], [ _1[1], _1[3].scan(/"([^"]+)"/).flatten ] ] }).to eq(legacy)
    expect(Rails.root.join("../.gitignore").read).to include("!tf-config/tenants/*/.terraform.lock.hcl", "!tf-config/test-tenant-root/*/.terraform.lock.hcl")
  end

  it "is stable: the same tenant and bucket give the same bytes, another tenant or bucket other ones" do
    expect(files.map(&:content)).to eq(files.map(&:content))
    expect(files.first(3).map { Generated::Header.digest(_1.body) }).not_to eq(files("api").first(3).map { Generated::Header.digest(_1.body) })
    expect(files(bucket: "other-bucket").first.content).not_to eq(files.first.content)
    expect(files(bucket: "other-bucket").drop(1).map(&:content)).to eq(files.drop(1).map(&:content))
  end

  # Legacy roots' files are hand-written: the generated ones say what each declares the same way, as a legacy root's
  # after VM-DNS-ZONE and TENANT-CREATE's hand edit, and the tenants variable a new root reads.
  it "declares the variables a legacy root does, and the tenants variable" do
    declared = ->(text) { text.scan(/^variable "([a-z_]+)"/).flatten.sort }
    legacy = declared.(Rails.root.join("../tf-config/projects/fleet/variables.tf").read)
    expect(declared.(by_name["variables.tf"].body)).to eq((legacy + [ "tenants" ]).sort)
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
    expect(Rails.root.join("../.github/workflows/infra-ci.yml").read).to include("tf-config/test-tenant-root/*/")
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
