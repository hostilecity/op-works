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
      everyone!("#{public_key(:second)} laptop")
      @dir.join("projects/kept/variables.tf").write(%(variable "tenants" {\n  default = {}\n}\n))
      @dir.join("fake/terraform").write(%(#!/bin/sh\necho "$@"\n))
      FileUtils.chmod(0o755, @dir.join("fake/terraform"))
      example.run
    end
  end

  # The keys on every instance, as the console writes them: nothing is planned without.
  def everyone!(*lines) = @dir.join("generated/ssh_keys.tfvars").write(Generated::PersonalKeysFile.new(lines:).content)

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

  # A public key ssh-keygen makes, or nil where it doesn't make that kind any more.
  def made(kind)
    Dir.mktmpdir do |dir|
      _, status = Open3.capture2e("ssh-keygen", "-q", *kind.split, "-N", "", "-C", "x", "-f", "#{dir}/key")
      File.read("#{dir}/key.pub") if status.success?
    end
  end

  # DEPLOY-KEY-INSTANCE: the file goes into first boot's data as it is.
  it "plans nothing in a root with a deploy key's file that isn't one plain public key" do
    file = @dir.join("tenants/web/instance_web-1.deploy.pub")
    good = [ "#{public_key} web-1-deploy-key\n", "#{public_key}\n", "#{public_key} web-1-deploy-key" ]
    [ "-t ecdsa -b 256", "-t ecdsa -b 384", "-t ecdsa -b 521", "-t rsa -b 3072", "-t rsa -b 4096" ].map { made(_1) }.each do |text|
      file.write(text)
      expect(tf("tenants/web", "plan").last).to eq(0), text
      expect(Generated::InstanceKeyFile.key(text)).to be_present, text
    end
    good.each do |text|
      file.write(text)
      expect(tf("tenants/web", "plan").last).to eq(0), text
    end
    bad = [ "", "#{public_key} a\n#{public_key(:second)} b\n", "#{public_key} a\nbootcmd: [ reboot ]\n", %(command="x" #{public_key} a\n), "#{public_key} a: b\n", "#{public_key} a # b\n", "#{public_key} a\r\n", VmAccessSupport.pair(:first).first, "\n#{public_key} a\n",
            "ssh-rsa AAAA\n", "ssh-ed25519 #{public_key.split.last.first(40)}\n", "sk-#{public_key}\n", *[ "-t rsa -b 2048", "-t dsa" ].filter_map { made(_1) } ]
    bad.each do |text|
      file.write(text)
      expect(tf("tenants/web", "plan")).to eq([ "", "./tenants/web/instance_web-1.deploy.pub isn't one plain public key: put it back as it was first\n", 2 ]), text
      expect(Generated::InstanceKeyFile.key(text)).to be_nil, text
    end
    expect(tf("fleet", "plan").last).to eq(0)
    file.write(good.first)
    linked = @dir.join("tenants/web/instance_web-2.deploy.pub").tap { _1.make_symlink(file) }
    expect(tf("tenants/web", "apply").last).to eq(2)
    linked.delete
    expect(tf("tenants/web", "apply").last).to eq(0)
    expect(good.map { Generated::InstanceKeyFile.key(_1) }).to all(eq(public_key))
  end

  it "passes the keys on every instance after the shared values (SSH-KEYS)" do
    @dir.join("shared.tfvars").write("a = 1\n")
    expect(tf("fleet", "plan").first).to include("-var-file=./shared.tfvars -var-file=./generated/ssh_keys.tfvars")
  end

  it "plans nothing without the keys on every instance, as the console wrote them, or while shared.tfvars has others (SSH-KEYS)" do
    file, shared = @dir.join("generated/ssh_keys.tfvars"), @dir.join("shared.tfvars")
    refused = [ "", "./generated/ssh_keys.tfvars is missing, empty or not as the console wrote it: put it back as it was first\n", 2 ]
    whole = file.read
    [ whole.sub("laptop", "lapdog"), "admin_ssh_public_keys = []\n", "", Generated::Header.wrap("admin_ssh_public_keys = []\n") ].each do |text|
      file.write(text)
      expect(tf("fleet", "plan")).to eq(refused), text
    end
    file.delete
    expect(tf("fleet", "apply")).to eq(refused)
    expect(tf("fleet", "init").last).to eq(0)
    shared.write("admin_ssh_public_keys = []\n")
    expect(tf("fleet", "plan")).to eq(refused)
    list = ->(*keys) { shared.write("admin_ssh_public_keys = [\n#{keys.map { "  \"#{_1}\",\n  # x\n" }.join}]\n") }
    list.("#{public_key(:second)} laptop")
    expect(tf("fleet", "plan").first).to include("shared.tfvars").and(satisfy { !_1.include?("ssh_keys.tfvars") }) # a commit from before the file
    file.write(whole)
    expect(tf("fleet", "plan").last).to eq(0)
    list.("#{public_key(:second)} laptop", "#{public_key} other")
    expect(tf("fleet", "plan")).to eq([ "", "./shared.tfvars and ./generated/ssh_keys.tfvars list different SSH keys: make them the same first\n", 2 ])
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
        case "$2-$folder" in validate-*bad*) exit 255 ;; test-*empty*) echo "Success! 0 passed, 0 failed." ;; test-*) printf 'Success!\\033[0m 10 passed, 0 failed.\\n' ;; esac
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
      expect([ code, out.last ]).to eq([ 1, "::error::terraform validate passed in 5 of 8 folders. Failed: bad-1 bad-2 noinit " ])
      expect(out).to include("== noinit FAILED", "noinit: no provider", "== bad-2 FAILED", "bad-2 validate two", "== e ok")
    end

    # Terraform calls that a success: a test that .gitignore kept out of git passed (review of #728).
    it "fails a test of a folder where none ran" do
      expect(each_of("test", "a", "b").then { |out, code| [ out.last, code ] }).to eq([ "terraform test passed in all 2 folders.", 0 ])
      out, code = each_of("test", "a", "empty")
      expect([ out.last, code ]).to eq([ "::error::terraform test passed in 1 of 2 folders. Failed: empty ", 1 ])
      expect(out).to include("== empty FAILED: no test ran", "== a ok")
    end

    # It said that all had passed, with Terraform never run (review of #636).
    it "passes only when every folder is known to have, whatever keeps that from being written down" do
      tool = ->(name, body) { @dir.join("fake/#{name}").write("#!/bin/sh\n#{body}\n").then { FileUtils.chmod(0o755, @dir.join("fake/#{name}")) } }
      tool.("mktemp", "exit 1")
      expect(each_of("validate", "a", "b")).to eq([ [ "::error::ci-each: no temporary folder, so nothing was checked" ], 1 ])
      tool.("mktemp", %([ "$1" = -d ] && exec /usr/bin/mktemp "$@"; exit 1)) # a folder's own output has nowhere to go
      expect(each_of("validate", "a", "b").then { |out, code| [ out.last, code ] }).to eq([ "::error::terraform validate passed in 0 of 2 folders. Failed: a b ", 1 ])
      expect(@dir.join("calls")).not_to exist
      @dir.join("fake/mktemp").delete
      tool.("xargs", "exit 0") # none was started
      expect(each_of("validate", "a").then { |out, code| [ out.last, code ] }).to eq([ "::error::terraform validate passed in 0 of 1 folders. Failed: ", 1 ])
      tool.("xargs", %(/usr/bin/xargs "$@"; rm -f "$OUT"/passed)) # nor is a count that is gone
      expect(each_of("validate", "a").last).to eq(1)
      @dir.join("fake/xargs").delete
      tool.("grep", "exit 2")
      expect(each_of("validate", "a").last).to eq(1)
      @dir.join("fake/grep").delete
      expect(each_of("validate", "a").last).to eq(0)
    end

    it "refuses no folders and any other command, and fails when Terraform isn't there" do
      expect(each_of("test")).to eq([ [ "ci-each: no folder to test" ], 2 ])
      expect(each_of("apply", "a").last).to eq(2)
      @dir.join("fake/terraform").delete
      expect(each_of("test", "a").last).to eq(1)
    end
  end
end
