require "rails_helper"

# What main's own roots and modules read, so that nothing new they read is left out when an approval stands because main
# changed nothing its plan is made from (Runs::MainMoved, FR-S.2).
RSpec.describe "what a root's plan reads" do
  let(:repo) { Rails.root.join("..") }

  it "is in the comparison: each file outside its root that a module reads" do
    outside = repo.glob("tf-config/modules/*/*.tf").flat_map do |file|
      file.read.scan(%r{\$\{path\.module\}/((?:\.\./)+[^"]+)}).flatten.map { file.dirname.join(_1).cleanpath.relative_path_from(repo.cleanpath).to_s }
    end
    expect(outside).to include("ansible/roles/volumes/files/opw-volume.sh")
    expect(outside).to all(start_with("tf-config/modules/").or(be_in(Runs::MainMoved::READS)))
  end

  it "is its own folder and the modules: a root reads no other file" do
    roots = repo.glob("tf-config/{projects,tenants}/*/{main,providers,tenants,variables}.tf").map(&:read)
    expect(roots.join("\n")).not_to match(/path\.(module|root|cwd)|\b(?:template)?file\w*\(/)
    expect(roots.join("\n").scan(/^\s*source\s*=\s*"(\.[^"]+)"/).flatten).to all(start_with("../../modules/"))
  end
end
