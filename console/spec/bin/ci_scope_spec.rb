require "rails_helper"
require "open3"

# bin/ci-scope, which decides what Console CI and Infra CI run (owner, 2026-12-22), in a repository of the spec's own,
# with a stand-in for gh that answers with the runs and jobs it is given.
RSpec.describe "bin/ci-scope" do
  # The script's lists, read in a process of its own: loaded here, its lines would count in the suite's coverage of app/
  # and lib/, though most of them run only in the processes these examples start.
  def lists
    script = 'load ARGV[0]; puts JSON.generate("areas" => CiScope::AREAS.transform_values { |areas| areas.transform_values(&:to_h) }, "specs" => CiScope::SPECS)'
    out, status = Open3.capture2(RbConfig.ruby, "-rjson", "-e", script, Rails.root.join("bin/ci-scope").to_s)
    expect(status).to be_success
    JSON.parse(out)
  end

  let(:dir) { Pathname(Dir.mktmpdir) }
  let(:repo) { dir.join("repo").tap(&:mkpath) }
  let(:runs) { [] }
  let(:full) { [ "bin/ci", "Image and Kamal config" ] }

  before do
    git("init", "-q", "-b", "main")
    dir.join("bin").mkpath
    dir.join("bin/gh").write(<<~SH)
      #!/bin/sh
      echo "$2" >> "#{dir}/calls"
      case "$2" in
        */workflows/*/runs\\?*) cat "#{dir}/runs.json" ;;
        */runs/*/jobs\\?*) id="${2#*/runs/}"; cat "#{dir}/jobs-${id%%/*}.json" ;;
        *) exit 1 ;;
      esac
    SH
    dir.join("bin/gh").chmod(0o755)
  end

  after { FileUtils.remove_entry(dir) }

  def git(*args)
    out, status = Open3.capture2e("git", "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=.none", *args, chdir: repo.to_s)
    raise out unless status.success?

    out.strip
  end

  # A commit that writes each file, on the current branch. Returns its SHA.
  def commit(*files)
    files.each { |file| repo.join(file).tap { _1.dirname.mkpath }.write(SecureRandom.hex) }
    git("add", "-A")
    git("commit", "-q", "--allow-empty", "-m", files.join(" "))
    git("rev-parse", "HEAD")
  end

  # A finished run for a push to main, whose named jobs succeeded and the others were skipped. Newest last.
  def ran(sha, *passed, **run)
    id = runs.size + 1
    runs << { id:, head_sha: sha, event: "push", head_branch: "main", conclusion: "success" }.merge(run)
    jobs = (full + [ "Services files", "Console CI" ]).union(passed).map { { name: _1, conclusion: passed.include?(_1) ? "success" : "skipped" } }
    dir.join("jobs-#{id}.json").write({ jobs: }.to_json)
  end

  def scope(workflow = "console-ci.yml", event: "push", path: "#{dir.join('bin')}:#{ENV.fetch('PATH')}")
    dir.join("runs.json").write({ workflow_runs: runs.reverse }.to_json) unless dir.join("runs.json").exist?
    dir.join("output").write("")
    env = { "PATH" => path, "GITHUB_EVENT_NAME" => event, "GITHUB_REPOSITORY" => "o/r", "GITHUB_OUTPUT" => dir.join("output").to_s }
    @log, status = Open3.capture2e(env, RbConfig.ruby, Rails.root.join("bin/ci-scope").to_s, workflow, chdir: repo.to_s)
    expect(status).to be_success, @log
    dir.join("runs.json").delete
    dir.join("output").read.lines(chomp: true).to_h { _1.split("=", 2) }
  end

  let(:nothing) { { "console" => "false", "specs" => "" } }
  let(:everything) { { "console" => "true", "specs" => "" } }

  describe "a push to main" do
    it "skips the suite for Terraform, Ansible and docs changes since the last commit that passed it" do
      ran(commit("console/app/a.rb"), *full)
      commit("tf-config/projects/network/access_tenant_web.tf", "tf-config/generated/tenants.tfvars")
      commit("ansible/roles/docker/tasks/main.yml", "ansible/playbook.yml", "docs/a.md")
      expect(scope).to eq(nothing)
      expect(dir.join("calls").read).to start_with("repos/o/r/actions/workflows/console-ci.yml/runs?branch=main&event=push&status=success&per_page=50\n")
    end

    it "runs it for anything bin/ci watches, hidden files and files moved away included" do
      ran(commit("console/app/a.rb"), *full)
      %w[console/app/b.rb console/.rubocop.yml console/.kamal/hooks/pre-deploy ansible/roles/docker/meta/console.yml ansible/requirements.yml .github/workflows/deploy.yml].each do |file|
        commit(file)
        expect(scope).to eq(everything), file
        git("reset", "-q", "--hard", "HEAD^")
      end
      repo.join("docs").mkpath
      git("mv", "console/app/a.rb", "docs/a.rb")
      git("commit", "-q", "-m", "moved")
      expect(scope).to eq(everything)
    end

    # The order that would deploy untested code if a push were compared with the one before it.
    it "runs it for a Terraform push after a console merge whose run failed, was superseded or is still going" do
      ran(commit("console/app/a.rb"), *full)
      commit("console/app/b.rb") # no successful run
      ran(commit("tf-config/a.tf"), "Console CI", conclusion: "failure")
      commit("tf-config/b.tf")
      expect(scope).to eq(everything)
    end

    it "looks past runs that skipped the suite, and never counts one of them, nor one whose image failed, as passing it" do
      ran(passed = commit("console/app/a.rb"), *full)
      3.times { ran(commit("tf-config/#{_1}.tf"), "Services files", "Console CI") }
      expect(scope).to eq(nothing)
      expect(@log).to include("console: last passed on #{passed}")

      ran(commit("console/app/b.rb"), "bin/ci", "Console CI") # its image job didn't pass
      commit("tf-config/c.tf")
      expect(scope).to eq(everything)
    end

    it "counts only successful runs of pushes to main" do
      sha = commit("console/app/a.rb")
      [ { event: "pull_request" }, { head_branch: "x" }, { conclusion: "failure" }, { head_sha: "main" } ].each { ran(sha, *full, **_1) }
      commit("tf-config/a.tf")
      expect(scope).to eq(everything)
      ran(sha, *full)
      expect(scope).to eq(nothing)
    end

    it "runs everything when anything is unclear" do
      commit("tf-config/a.tf")
      expect(scope).to eq(everything) # no run at all
      ran(git("rev-parse", "HEAD"), *full)
      expect(scope).to eq(nothing)
      dir.join("runs.json").write('{"message":"Bad credentials"}')
      expect(scope).to eq(everything)
      dir.join("runs.json").write("<html>")
      expect(scope).to eq(everything)
      dir.join("jobs-1.json").delete # the API fails
      expect(scope).to eq(everything)
      expect(scope(event: "workflow_dispatch")).to eq(everything)
    end

    it "runs everything when the commit that passed isn't an ancestor: a force push, a re-run of an older run, or a shallow clone" do
      older = commit("tf-config/a.tf")
      ran(commit("tf-config/b.tf"), *full)
      git("reset", "-q", "--hard", older)
      expect(scope).to eq(everything)
      expect(@log).to include("isn't an ancestor")
      runs.clear
      ran("a" * 40, *full)
      expect(scope).to eq(everything)
    end

    it "runs only the specs that read the changed files outside console/, whichever push since then changed them" do
      ran(commit("console/app/a.rb"), *full)
      commit("tf-config/tenants/web/instance_web.services.yml")
      commit("ansible/roles/docker/tasks/main.yml")
      expect(scope).to eq("console" => "false", "specs" => "spec/services/generated/services_file_spec.rb")
      commit("console/app/b.rb")
      expect(scope).to eq(everything) # bin/ci has them
    end
  end

  describe "a pull request" do
    # GitHub's merge of the pull request into main.
    def pull(*files)
      commit("README.md")
      git("checkout", "-q", "-b", "pr")
      commit(*files)
      git("checkout", "-q", "main")
      commit("console/on_main_since.rb")
      git("merge", "-q", "--no-ff", "-m", "merge", "pr")
    end

    it "needs what its own files need, not what changed on main meanwhile, without asking GitHub" do
      pull("tf-config/tenants/web/instance_web.tf", "ansible/roles/docker/tasks/main.yml")
      expect(scope(event: "pull_request")).to eq("console" => "false", "specs" => "spec/services/generated/services_file_spec.rb spec/services/generated/instance_file_spec.rb")
      expect(dir.join("calls")).not_to exist
    end

    it "runs the suite for a console change, and when the checkout isn't a merge" do
      pull("console/app/a.rb", "tf-config/a.tf")
      expect(scope(event: "pull_request")).to eq(everything)
      git("checkout", "-q", "pr")
      expect(scope(event: "pull_request")).to eq(everything)
    end
  end

  describe "Infra CI" do
    let(:every_job) { [ "Terraform fmt and validate", "Packer validate", "ansible-lint" ] }

    it "runs only the jobs whose files changed, each since it last passed" do
      ran(commit("images/debian13.pkr.hcl"), *every_job)
      commit("tf-config/a.tf")
      expect(scope("infra-ci.yml")).to eq("terraform" => "true", "packer" => "false", "ansible" => "false")
      ran(git("rev-parse", "HEAD"), every_job.first)
      commit("ansible/roles/docker/tasks/main.yml")
      expect(scope("infra-ci.yml")).to eq("terraform" => "false", "packer" => "false", "ansible" => "true")
      commit("tf-config/tenants/web/instance_web.services.yml")
      expect(scope("infra-ci.yml")).to eq("terraform" => "true", "packer" => "false", "ansible" => "true")
      commit(".github/workflows/infra-ci.yml")
      expect(scope("infra-ci.yml").values).to all(eq("true"))
    end

    it "runs Terraform's for the script cloud-init embeds, Ansible's for the image script its tests read, none for the console" do
      ran(commit("README.md"), *every_job)
      commit("console/app/a.rb")
      expect(scope("infra-ci.yml").values).to all(eq("false"))
      ran(commit("ansible/roles/volumes/files/opw-volume.sh"), every_job.last)
      expect(scope("infra-ci.yml")).to eq("terraform" => "true", "packer" => "false", "ansible" => "false")
      ran(git("rev-parse", "HEAD"), *every_job)
      commit("images/scripts/base.sh")
      expect(scope("infra-ci.yml")).to eq("terraform" => "false", "packer" => "true", "ansible" => "true")
    end
  end

  it "runs everything when git or gh can't be run" do
    ran(commit("console/app/a.rb"), *full)
    dir.join("empty").mkpath
    expect(scope(path: dir.join("empty").to_s)).to eq(everything)
  end

  it "names the jobs as the workflows do, so a renamed job isn't one that never passed" do
    lists.fetch("areas").each do |workflow, areas|
      jobs = YAML.safe_load_file(Rails.root.join("../.github/workflows", workflow))["jobs"].values.map { _1["name"] }
      areas.each_value { |area| expect(jobs).to include(*area.fetch("jobs")) }
    end
  end

  # A spec that reads a file outside console/ which nothing watches would pass its pull request and fail on main later.
  it "watches every file outside console/ that a spec reads" do
    top = Rails.root.join("..")
    areas, specs = lists.values_at("areas", "specs")
    whole = areas.dig("console-ci.yml", "console", "paths")
    matches = ->(patterns, name) { patterns.any? { File.fnmatch?(_1, name, File::FNM_PATHNAME | File::FNM_DOTMATCH | File::FNM_EXTGLOB) } }
    # Copies of these are made, of which only the catalog is read.
    copied = { "ansible" => %w[spec/services/runs/services_sync_spec.rb spec/tasks/services_tasks_spec.rb], "ansible/roles" => %w[spec/jobs/propose_job_spec.rb spec/jobs/service_change_jobs_spec.rb] }
    expect(specs.keys.reject { Rails.root.join(_1).file? }).to be_empty
    found = Rails.root.glob("spec/**/*.rb").flat_map do |path|
      spec = path.relative_path_from(Rails.root).to_s
      next [] if %w[spec/bin/ci_scope_spec.rb spec/config/workflows_spec.rb].include?(spec) # the workflows, and names only

      text = path.read
      named = text.scan(/Rails\.root\.join\("\.\.\/([^"#]+)"/).flatten
      named += text.scan(/\brepo\.(?:join|glob)\("([^"#]+)"/).flatten if text.match?(/repo(?:\)| =).*Rails\.root\.join\("\.\."\)/)
      named.reject { copied[_1]&.include?(spec) }.map { [ spec, _1 ] }
    end
    expect(found.size).to be > 20
    found.each do |spec, name|
      watched = whole + specs.fetch(spec, [])
      # A file is watched itself; a folder or a glob, by a pattern equal to it or for what is in it.
      ok = matches.(watched, name) || watched.include?(name) || (!top.join(name).file? && watched.any? { _1.start_with?("#{name}/") })
      expect(ok).to be(true), "#{spec} reads #{name}, which console/bin/ci-scope doesn't watch: add it to SPECS"
    end
  end
end
