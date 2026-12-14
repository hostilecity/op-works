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
end
