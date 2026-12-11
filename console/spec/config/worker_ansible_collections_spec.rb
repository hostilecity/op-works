require "rails_helper"

# The worker runs the playbooks with only the collections its image installs (Runs::AnsibleWork::COLLECTIONS_PATH): every
# one ansible/requirements.yml pins must be installed by the Dockerfile at the same version, or a role fails on the
# worker with "couldn't resolve module/action" while CI, which installs from requirements.yml, passes (change #2).
RSpec.describe "The worker image's Ansible collections" do
  it "installs each collection ansible/requirements.yml pins, at that version" do
    pinned = YAML.safe_load(Rails.root.join("../ansible/requirements.yml").read).fetch("collections").to_h { [ _1.fetch("name"), _1.fetch("version").to_s ] }
    dockerfile = Rails.root.join("Dockerfile").read
    expect(pinned.keys).to eq(%w[community.docker])
    expect(dockerfile).to include("ARG COMMUNITY_DOCKER_VERSION=#{pinned.fetch('community.docker')}\n")
    expect(dockerfile).to match(/^ARG COMMUNITY_DOCKER_COMMIT=\h{40}$/)
    expect(dockerfile).to include("-p #{Runs::AnsibleWork::COLLECTIONS_PATH} ")
  end
end
