require "rails_helper"

# Where terraform init's providers come from (TERRAFORM-PROVIDER-MIRROR). Terraform itself, with no network, is
# bin/provider-mirror-check's, which Infra CI runs.
RSpec.describe Runs::TerraformProviders do
  let(:dir) { Pathname(Dir.mktmpdir) }
  let(:root) { dir.join("root").tap(&:mkpath) }
  let(:packages) { dir.join("packages") }
  let(:cache) { dir.join("cache").tap(&:mkpath) }
  let(:config) { dir.join("work/terraformrc").tap { _1.dirname.mkpath } }
  let(:env) { { "HOME" => dir.to_s, "TF_PLUGIN_CACHE_DIR" => cache.to_s, "TF_CLI_CONFIG_FILE" => config.to_s, "GOOGLE_CREDENTIALS" => "key" } }
  let(:registry) { { "vsphere" => "a zip of vsphere", "cloudflare" => "a zip of cloudflare" } } # what it has, by type
  let(:runs) { [] }
  let(:said) { [] }

  after { FileUtils.rm_rf(dir) }

  # terraform providers mirror, of what its main.tf names.
  def run(argv, env:, chdir:, allow_failure:)
    wanted = File.read("#{chdir}/main.tf").scan(/source  = "(.*)"\n\s+version = "(.*)"/)
    runs << [ argv, env.keys, wanted ]
    found = wanted.select { |source, _| registry.key?(source.split("/").last) }
    found.each do |source, version|
      zip = Pathname(chdir).join("mirror", source, "terraform-provider-#{source.split('/').last}_#{version}_linux_amd64.zip")
      zip.dirname.mkpath
      zip.write(registry.fetch(source.split("/").last))
    end
    allow_failure && found == wanted ? 0 : 1
  end

  def lock(*entries)
    root.join(".terraform.lock.hcl").write(entries.map { |address, version, *hashes| %(provider "registry.terraform.io/#{address}" {\n  version     = "#{version}"\n  constraints = "#{version}"\n  hashes = [\n#{hashes.map { "    \"#{_1}\",\n" }.join}  ]\n}\n) }.join("\n"))
  end

  def zh(content) = "zh:#{Digest::SHA256.hexdigest(content)}"

  def vsphere(*more) = [ "hashicorp/vsphere", "2.12.0", *more, "zh:#{'0' * 64}", zh("a zip of vsphere") ]

  def cloudflare = [ "cloudflare/cloudflare", "4.52.8", zh("a zip of cloudflare") ]

  def prepare(**) = described_class.new(root:, env:, packages:, platform: "linux_amd64").prepare(run: method(:run), say: said.method(:<<), **)

  def mirror = dir.join("work/providers").children.sole

  def kept = packages.glob("**/*", File::FNM_DOTMATCH).select(&:file?).map { _1.basename.to_s }

  it "fetches a locked provider once, checks it and keeps it, and then asks no registry" do
    lock(vsphere, cloudflare)
    expect(prepare).to eq(env)
    argv, given, wanted = runs.sole
    expect(argv).to eq(%w[terraform providers mirror -platform=linux_amd64 mirror])
    expect(given).to eq(%w[HOME TF_CLI_CONFIG_FILE]) # no credential
    expect(wanted).to eq([ %w[registry.terraform.io/hashicorp/vsphere 2.12.0], %w[registry.terraform.io/cloudflare/cloudflare 4.52.8] ])
    expect(said).to eq([ "This worker doesn't have hashicorp/vsphere 2.12.0, cloudflare/cloudflare 4.52.8 yet: fetching." ])
    expect(kept).to contain_exactly("terraform-provider-vsphere_2.12.0_linux_amd64.zip", "terraform-provider-cloudflare_4.52.8_linux_amd64.zip")
    expect(dir.join("work").children.map { _1.basename.to_s }).to contain_exactly("terraformrc", "providers")

    both = '"registry.terraform.io/hashicorp/vsphere", "registry.terraform.io/cloudflare/cloudflare"'
    expect(config.read).to eq(<<~HCL)
      provider_installation {
        filesystem_mirror {
          path    = "#{mirror}"
          include = [#{both}]
        }
        direct {
          exclude = [#{both}]
        }
      }
    HCL
    expect(mirror.join("registry.terraform.io/hashicorp/vsphere/terraform-provider-vsphere_2.12.0_linux_amd64.zip").read).to eq("a zip of vsphere")
    prepare
    expect(runs.size).to eq(1)

    # Another root of the same workspace: its own folder, so the first one's links stay.
    other = dir.join("other").tap(&:mkpath)
    FileUtils.cp(root.join(".terraform.lock.hcl"), other)
    first = mirror
    described_class.new(root: other, env:, packages:, platform: "linux_amd64").prepare(run: method(:run))
    expect(dir.join("work/providers").children.size).to eq(2)
    expect(first).to exist
  end

  it "fetches a new version alone, and keeps the old one for the roots that still lock it" do
    lock(vsphere, cloudflare)
    prepare
    registry["vsphere"] = "a newer zip"
    lock([ "hashicorp/vsphere", "2.13.0", zh("a newer zip") ], cloudflare)
    prepare
    expect(runs.last.last).to eq([ %w[registry.terraform.io/hashicorp/vsphere 2.13.0] ])
    lock(vsphere, cloudflare)
    registry.clear
    prepare
    expect(runs.size).to eq(2)
  end

  it "says what is missing and which hosts it needs, and keeps what it did get" do
    lock(vsphere, [ "browningluke/opnsense", "0.26.0", zh("x") ], [ "hashicorp/random", "3.7.2", zh("y") ])
    expect { prepare }.to raise_error(Runs::Failure, "this worker doesn't have browningluke/opnsense 0.26.0, hashicorp/random 3.7.2 yet, and couldn't fetch them: see the log. If it couldn't connect, it needs outbound rules to " \
      "registry.terraform.io, github.com, release-assets.githubusercontent.com, releases.hashicorp.com (443). Nothing was run") { expect(_1.reason).to eq("error") }
    expect(kept).to eq(%w[terraform-provider-vsphere_2.12.0_linux_amd64.zip])
    lock([ "hashicorp/random", "3.7.2", zh("y") ])
    expect { prepare }.to raise_error(Runs::Failure, /couldn't fetch it: see the log\. If it couldn't connect, it needs outbound rules to registry\.terraform\.io, releases\.hashicorp\.com \(443\)/)
  end

  it "never uses a zip that isn't whole, or one the lock file doesn't have" do
    lock(vsphere)
    prepare
    zip = packages.glob("**/*.zip").sole
    zip.write("a zip of")
    zip.dirname.join(".part").write("a z") # from a worker killed while it copied
    prepare
    expect([ runs.size, zip.read, zip.dirname.join(".part").exist? ]).to eq([ 2, "a zip of vsphere", false ])
    zip.delete
    registry["vsphere"] = "another zip"
    expect { prepare }.to raise_error(Runs::Failure, "the registry's hashicorp/vsphere 2.12.0 isn't the one the root's lock file has: nothing was run")
    expect(kept).to eq([])
  end

  describe "with Terraform's plugin cache" do
    let(:folder) { cache.join("registry.terraform.io/hashicorp/vsphere/2.12.0/linux_amd64") }
    # As Go's dirhash.Hash1 is defined.
    let(:hash) { "h1:#{Base64.strict_encode64(Digest::SHA256.digest("#{Digest::SHA256.hexdigest('text')}  LICENSE\n#{Digest::SHA256.hexdigest('binary')}  terraform-provider-vsphere_v2.12.0_x5\n"))}" }

    before do
      folder.mkpath
      folder.join("terraform-provider-vsphere_v2.12.0_x5").write("binary")
      folder.join("LICENSE").write("text")
    end

    it "takes one from there when the lock file has its hash, without a zip or a network" do
      lock(vsphere(hash))
      registry.clear
      expect(prepare).to eq(env)
      expect(runs).to eq([])
      link = mirror.join("registry.terraform.io/hashicorp/vsphere/2.12.0/linux_amd64")
      expect([ link.symlink?, link.realpath ]).to eq([ true, folder.realpath ])
    end

    it "leaves it alone when the lock file doesn't have its hash, as another run may be using it" do
      lock(vsphere("h1:of-a-mac"))
      expect(prepare).to eq(env.except("TF_PLUGIN_CACHE_DIR"))
      expect(runs.size).to eq(1)
    end

    it "leaves it alone while init adds a provider" do
      lock(vsphere(hash))
      expect(prepare(locks: true)).to eq(env.except("TF_PLUGIN_CACHE_DIR"))
    end
  end

  it "leaves a root without a lock file, or a provider with no zip hash, to Terraform" do
    expect(prepare).to eq(env)
    expect(config.read).to eq("")
    lock([ "hashicorp/vsphere", "2.12.0", "h1:only" ])
    prepare
    expect([ config.read, runs ]).to eq([ "", [] ])
  end

  it "reads the lock file the console generates for a new tenant" do
    root.join(".terraform.lock.hcl").write(Generated::TenantRoot.files(tenant: "web", bucket: "tf-state-example").last.content)
    expect(described_class.new(root:, env:, packages:).locked.map(&:name)).to contain_exactly("hashicorp/vsphere", "cloudflare/cloudflare")
  end
end
