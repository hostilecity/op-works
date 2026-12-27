require "rails_helper"
require "open3"

# tf-config/bin/tf (ADR 0012, TENANT-CREATE): runs Terraform in a legacy tenant's or a system root (a name in
# tf-config/projects/) or a new tenant's (tenants/<name>), passing the tenants file only to the roots that read it: the
# host and network roots, new tenants' roots, and a legacy root that still declares the tenants variable.
RSpec.describe "tf-config/bin/tf" do
  around do |example|
    Dir.mktmpdir do |dir|
      @dir = Pathname(dir)
      FileUtils.cp_r(Rails.root.join("../tf-config/bin"), @dir.join("bin"))
      %w[projects/fleet projects/network projects/kept tenants/web generated fake].each { FileUtils.mkdir_p(@dir.join(_1)) }
      @dir.join("generated/tenants.tfvars").write("tenants = {}\n")
      @dir.join("projects/kept/variables.tf").write(%(variable "tenants" {\n  default = {}\n}\n))
      @dir.join("fake/terraform").write(%(#!/bin/sh\necho "$@"\n))
      FileUtils.chmod(0o755, @dir.join("fake/terraform"))
      example.run
    end
  end

  def tf(*args)
    out, err, status = Open3.capture3({ "PATH" => "#{@dir.join('fake')}:/usr/bin:/bin" }, "sh", @dir.join("bin/tf").to_s, *args)
    [ out.gsub(@dir.to_s, "."), err.gsub(@dir.to_s, "."), status.exitstatus ]
  end

  def tenants_file?(root) = tf(root, "plan").first.include?("-var-file=./generated/tenants.tfvars")

  it "passes the tenants file to the system roots, new tenants' roots and a legacy root still declaring it, never another" do
    expect(%w[network tenants/web kept fleet].map { tenants_file?(_1) }).to eq([ true, true, true, false ])
    expect(tf("tenants/web", "plan").first).to start_with("-chdir=./tenants/web plan -var-file=")
    expect(tf("fleet", "init").first).to eq("-chdir=./projects/fleet init\n")
  end

  it "refuses a root that isn't one, and a tenant's name that isn't one" do
    expect(tf("tenants/nope", "plan")).to eq([ "", "no such root: tenants/nope (./tenants/nope)\n", 2 ])
    [ "tenants/../projects", "tenants/Web", "tenants/", "tenants/9x" ].each { expect(tf(_1, "plan").last).to eq(2), _1 }
    expect(tf("tenants/#{'a' * 25}", "plan")[1]).to eq("not a tenant's name: #{'a' * 25} (24 characters at most)\n")
    expect(tf("../etc", "plan")[1]).to eq("no such root: ../etc (a name in ./projects/, or tenants/<name>)\n")
    expect(tf("nowhere", "plan")[1]).to eq("no such root: nowhere (./projects/nowhere)\n")
  end

  # Infra CI's validate and test of every folder, four at a time.
  describe "ci-each" do
    before do
      @dir.join("fake/terraform").write(<<~SH)
        #!/bin/sh
        folder=${1#-chdir=}
        echo "$folder $2 ${TF_PLUGIN_CACHE_DIR-none}" >> "#{@dir}/calls"
        case "$2-$folder" in init-*noinit) echo "$folder: no provider" >&2; exit 1 ;; esac
        echo "$folder $2 one"; sleep 0.05; echo "$folder $2 two" >&2
        case "$2-$folder" in validate-*bad*) exit 255 ;; esac
      SH
    end

    def each_of(*args) = Open3.capture2e({ "PATH" => "#{@dir.join('fake')}:/usr/bin:/bin", "TF_PLUGIN_CACHE_DIR" => "/shared" }, @dir.join("bin/ci-each").to_s, *args).then { |out, status| [ out.lines(chomp: true), status.exitstatus ] }

    it "keeps each folder's output together, and never shares a provider cache between them" do
      folders = (1..9).map { "root #{_1}" }
      out, code = each_of("validate", *folders)
      expect([ code, out.last ]).to eq([ 0, "terraform validate passed in all 9 folders." ])
      expect(out[..-2].each_slice(3).sort).to eq(folders.map { [ "== #{_1} ok", "#{_1} validate one", "#{_1} validate two" ] })
      expect(@dir.join("calls").readlines(chomp: true)).to match_array(folders.flat_map { [ "#{_1} init none", "#{_1} validate none" ] })
    end

    it "goes on after a failure, whatever its status, and names every folder that failed" do
      out, code = each_of("validate", "bad-1", "a", "noinit", "b", "c", "d", "bad-2", "e")
      expect([ code, out.last ]).to eq([ 1, "::error::terraform validate failed in: bad-1 bad-2 noinit (8 of 8 folders finished)" ])
      expect(out).to include("== noinit FAILED", "noinit: no provider", "== bad-2 FAILED", "bad-2 validate two", "== e ok")
    end

    it "refuses no folders and any other command, and fails when Terraform isn't there" do
      expect(each_of("test")).to eq([ [ "ci-each: no folder to test" ], 2 ])
      expect(each_of("apply", "a").last).to eq(2)
      @dir.join("fake/terraform").delete
      expect(each_of("test", "a").last).to eq(1)
    end
  end
end
