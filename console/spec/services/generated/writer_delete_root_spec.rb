require "rails_helper"

# The writer's one exception (LEGACY-TENANT-DELETE, ADR 0023 point 3, amending ADR 0004): a legacy tenant's whole root
# folder, hand-written files included, only for its own tenant_root change, only whole, and only while its deletion's
# checks pass again under the request lock. Any other kind removing a hand-written file is still refused.
RSpec.describe Generated::Writer do
  let(:writer) { described_class.new(@root) }
  let(:tenant) { Tenant.find_by!(key: "legacy/homealert") }
  let(:folder) { "tf-config/projects/homealert" }
  let(:check_run) { Run.create!(job_type: "plan", parameters: { "root" => "legacy/homealert" }, root: "legacy/homealert", state: "succeeded", summary: "No changes.", **Run.starter_columns(Audit::SYSTEM)) }
  let(:files) { %w[README.md backend.tf providers.tf variables.tf] }

  around do |example|
    Dir.mktmpdir do |dir|
      @root = dir
      FileUtils.mkdir_p([ File.join(dir, folder), File.join(dir, "tf-config/projects/network"), File.join(dir, "tf-config/projects/fleet") ])
      example.run
    end
  end

  before do
    files.each { File.write(at("#{folder}/#{_1}"), "# hand-written\n") }
    File.write(at("tf-config/projects/fleet/providers.tf"), "# hand-written\n")
    tenant.update!(root_resources: 0, root_checked_at: Time.current, root_check_run: check_run, root_files: files, root_port_groups: [])
  end

  def at(path) = File.join(@root, path)

  def deletion(root: "legacy/homealert", kind: "tenant_root") = ChangeRequest.new(root:, kind:, title: "x", files: [ { "tenant_root" => { "tenant" => root, "step" => "delete" } } ])

  def refused(path = folder, change: deletion)
    expect { writer.delete_root(path, change:) }.to raise_error(Generated::Refused) { |e| return [ e.reason, e.message ] }
  end

  it "deletes the whole folder, file by file, and nothing beside it" do
    expect(writer.delete_root(folder, change: deletion)).to eq(files.map { "#{folder}/#{_1}" })
    expect(File).not_to exist(at(folder))
    expect(File).to exist(at("tf-config/projects/fleet/providers.tf"))
    expect(Dir.children(at("tf-config/projects")).sort).to eq(%w[fleet network])
  end

  it "refuses any other path, kind or root, deleting nothing" do
    expect(refused("tf-config/projects/network", change: deletion(root: "network"))).to eq([ :outside, %(The console deletes a whole root folder only for an emptied legacy tenant, in its own tenant_root change: not "tf-config/projects/network".) ])
    expect(refused("tf-config/projects/fleet")[0]).to eq(:outside) # not the change's own root
    expect(refused(change: deletion(kind: "retire"))[0]).to eq(:outside)
    expect(refused("tf-config/tenants/homealert")[0]).to eq(:outside)
    expect(refused("#{folder}/providers.tf")[0]).to eq(:outside)
    expect(Dir.children(at(folder)).sort).to eq(files)
  end

  it "never lets another kind delete a hand-written file" do
    expect { writer.delete("#{folder}/providers.tf") }.to raise_error(Generated::Refused) { expect(_1.reason).to eq(:outside) }
    expect(File).to exist(at("#{folder}/providers.tf"))
  end

  it "refuses while the deletion's checks don't pass again, or the tenant isn't a current legacy one" do
    Instance.create!(tenant: "legacy/homealert", name: "security", address: "module.security", in_git: true, in_state: true)
    expect(refused).to eq([ :refused, "#{folder} can't be deleted now: homealert (Legacy) still has security: move or retire it first." ])
    Instance.delete_all
    tenant.update!(deleted_at: Time.current)
    expect(refused).to eq([ :refused, "#{folder} can't be deleted now: homealert (Legacy) isn't a current legacy tenant." ])
    expect(Dir.children(at(folder)).sort).to eq(files)
  end

  it "refuses a folder that isn't a real one, or holds anything but plain files, or a VM's file" do
    File.write(at("#{folder}/instance_security.tf"), "# generated\n")
    expect(refused).to eq([ :not_empty, "#{folder}/instance_security.tf is still on main: retire or move its instance, and tidy its move, first." ])
    File.delete(at("#{folder}/instance_security.tf"))
    FileUtils.mkdir_p(at("#{folder}/.terraform"))
    expect(refused).to eq([ :outside, "#{folder}/.terraform isn't a regular file: the console removes a root folder only as plain files, never through a link." ])
    FileUtils.rm_rf(at("#{folder}/.terraform"))
    File.symlink("/etc/hostname", at("#{folder}/zz.tf"))
    expect(refused[0]).to eq(:outside)
    File.delete(at("#{folder}/zz.tf"))
    expect(Dir.children(at(folder)).sort).to eq(files)

    FileUtils.mv(at(folder), at("elsewhere"))
    File.symlink(at("elsewhere"), at(folder))
    expect(refused).to eq([ :outside, "#{folder} is not a folder in the repository." ])
    File.delete(at(folder))
    expect(refused).to eq([ :outside, "#{folder} is not a folder in the repository." ])
    expect(Dir.children(at("elsewhere")).sort).to eq(files)
  end

  it "refuses a folder that changed while it was being deleted" do
    calls = 0
    allow(Dir).to receive(:children).and_wrap_original { |original, path| (calls += 1) == 2 ? original.(path) + [ "new.tf" ] : original.(path) }
    expect(refused).to eq([ :outside, "#{folder} changed while the console was deleting it." ])
    expect(Dir.children(at(folder)).sort).to eq(files)
  end
end
