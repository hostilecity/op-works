require "rails_helper"
require "rake"

# bin/rails services:write (P4-ROLES, #50): an instance's services file by hand, until P4-INSTALL.
RSpec.describe "services tasks" do
  before(:all) { Rails.application.load_tasks if Rake::Task.tasks.none? { _1.name == "services:write" } }

  let(:root) { Pathname(Dir.mktmpdir) }
  let(:runner) { { "docker" => {}, "github_runner" => { "target" => "repo:example-org/infra", "runners" => 1, "labels" => [ "deploy" ], "user" => "runner" } } }

  before do
    FileUtils.cp_r(Rails.root.join("../ansible"), root)
    root.join("tf-config/projects/platform").mkpath
    root.join("tf-config/projects/platform/instance_runner.tf").write("# the instance\n")
  end

  after { FileUtils.rm_rf(root) }

  def run(env)
    env = { "ROOT" => root.to_s, "TENANT" => "legacy/platform", "NAME" => "runner", "SERVICES" => runner.to_json }.merge(env)
    saved = env.keys.index_with { ENV[_1] }
    env.each { ENV[_1] = _2 }
    output = StringIO.new
    stdout, $stdout = $stdout, output
    Rake::Task["services:write"].tap(&:reenable).invoke
    output.string
  ensure
    $stdout = stdout
    saved.each { ENV[_1] = _2 }
  end

  it "writes a generated, checked file beside the instance's, and writes it again while intact" do
    expect(run({})).to eq("Wrote tf-config/projects/platform/instance_runner.services.yml.\n")
    path = root.join("tf-config/projects/platform/instance_runner.services.yml")
    expect(Generated::ServicesFile.read(path.read, catalog: ServiceCatalog.new(root))).to eq(runner)
    expect(run({})).to include("Wrote")
  end

  it "refuses an instance with no file, a file edited by hand, and services the catalog refuses" do
    expect { run("NAME" => "ghost") }.to raise_error(SystemExit).and output(%r{No instance ghost in legacy/platform}).to_stderr
    root.join("tf-config/projects/platform/instance_runner.services.yml").write("docker: {}\n")
    expect { run({}) }.to raise_error(SystemExit).and output(/edited by hand/).to_stderr
    expect { run("NAME" => "other", "SERVICES" => '{"github_runner":{}}') }.to raise_error(SystemExit).and output(/Refused: /).to_stderr
    expect { run("SERVICES" => "{") }.to raise_error(SystemExit).and output(/Refused: /).to_stderr
    expect { run("SERVICES" => "[]") }.to raise_error(SystemExit).and output(/must be a JSON object/).to_stderr
    expect { run("SERVICES" => '{"docker":[]}') }.to raise_error(SystemExit).and output(/must be a JSON object/).to_stderr
    root.join("tf-config/projects/platform/instance_runner.services.yml").delete
    File.symlink("/tmp/elsewhere.yml", root.join("tf-config/projects/platform/instance_runner.services.yml"))
    expect { run({}) }.to raise_error(SystemExit).and output(/is a symlink/).to_stderr
    expect(File).not_to exist("/tmp/elsewhere.yml")
  end
end
