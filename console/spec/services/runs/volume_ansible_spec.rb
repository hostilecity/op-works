require "rails_helper"

# What a change's own run asks the volumes role to do on an instance (VOLUME-DISKS, VOLUME-DELETE-ATTACHED), and why a play
# didn't get in. The role and its scripts have their own tests (ansible/tests).
RSpec.describe Runs::VolumeAnsible do
  let(:ansible) { described_class.new(run: nil, credentials: {}, ssh_user: "engineer") }
  let(:asked) { [] }

  before do
    allow(ansible).to receive(:ansible_host).and_return("db-1.example.net")
    allow(ansible).to receive(:playbook) { |*args, **options| asked << [ args[2], options.slice(:file, :extra_vars, :check) ] }
  end

  it "unmounts one volume, with the script's options when it is to be proven" do
    ansible.unmount(nil, nil, "shop", "db-1", "logs")
    ansible.unmount(nil, nil, "shop", "db-1", "logs", options: %w[--prove --again])
    expect(asked).to eq([ [ "db-1.example.net", { file: "volumes.yml", extra_vars: { "volumes_unmount" => "logs" }, check: false } ],
                          [ "db-1.example.net", { file: "volumes.yml", extra_vars: { "volumes_unmount" => "logs", "volumes_unmount_options" => %w[--prove --again] }, check: false } ] ])
  end

  it "mounts one volume by its unit, whatever the inventory lists" do
    ansible.mount(nil, nil, "shop", "db-1", { "name" => "logs", "unit" => 2 })
    expect(asked.sole.last[:extra_vars]).to eq("instance_volumes" => [ { "name" => "logs", "unit" => 2 } ])
    role = YAML.load_file(Rails.root.join("../ansible/roles/volumes/tasks/main.yml")).to_s
    expect(role).to include("instance_volumes", "item.name", "item.unit", "volumes_unmount_options")
  end

  it "says why nobody got in, or nothing when somebody did" do
    expect(ansible.problem("db-1")).to be_nil
    ansible.instance_variable_set(:@reach_problem, :reach)
    expect(ansible.problem("db-1")).to eq("Can't reach db-1: check that it's on and that its address is right.")
  end
end
