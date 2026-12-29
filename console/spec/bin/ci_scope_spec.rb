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

  def scope(workflow = "console-ci-full.yml", event: "push", path: "#{dir.join('bin')}:#{ENV.fetch('PATH')}")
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
      commit("ansible/roles/docker/handlers/main.yml", "ansible/playbook.yml", "docs/a.md")
      expect(scope).to eq(nothing)
      expect(dir.join("calls").read).to start_with("repos/o/r/actions/workflows/console-ci-full.yml/runs?branch=main&event=push&status=success&per_page=50\n")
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
      expect(scope).to eq("console" => "false", "specs" => "spec/services/generated/services_file_spec.rb spec/models/service_catalog_spec.rb")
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
      expect(scope(event: "pull_request")).to eq("console" => "false", "specs" => "spec/services/generated/services_file_spec.rb spec/services/generated/instance_file_spec.rb spec/services/runs/console_key_spec.rb spec/models/service_catalog_spec.rb")
      expect(dir.join("calls")).not_to exist
    end

    describe "of what the console generates alone" do
      let(:none) { %w[packer ansible real].index_with("false") }

      # Changes #139 to #142 of 2026-12-29.
      it "has all its checks in the one job of each workflow, decided by its files" do
        [ [ %w[tf-config/tenants/platform/instance_tunnel.services.yml tf-config/tenants/platform/instance_tunnel.tunnel.tf], "true" ], [ %w[tf-config/projects/network/access_tenant_web.tf], "false" ],
          [ %w[tf-config/tenants/web/backend.tf tf-config/tenants/web/.terraform.lock.hcl tf-config/generated/tenants.tfvars], "false" ] ].each do |files, inventory|
          pull(*files)
          expect(scope("infra-ci.yml", event: "pull_request")).to eq("generated" => "true", "terraform" => "true", "inventory" => inventory, **none), files.join(" ")
          console = scope("console-ci.yml", event: "pull_request")
          expect(console).to include("generated" => "true", "console" => "false")
          expect(console["specs"]).to eq(scope(event: "pull_request")["specs"])
          git("branch", "-qD", "pr")
        end
        expect(dir.join("calls")).not_to exist
      end

      it "isn't one when it changes any other file, also by moving one, or when that can't be told" do
        %w[tf-config/modules/vm/main.tf tf-config/tenants/web/main.tf tf-config/projects/network/variables.tf docs/a.md console/bin/ci-scope .github/workflows/infra-ci.yml .github/actions/terraform/action.yml].each do |file|
          pull("tf-config/tenants/web/instance_web.tf", file)
          %w[console-ci.yml infra-ci.yml].each { expect(scope(_1, event: "pull_request")["generated"]).to eq("false"), file }
          expect(@log).to include("not only what the console generates: #{file}")
          git("branch", "-qD", "pr")
        end
        commit("tf-config/modules/a.tf")
        git("checkout", "-q", "-b", "pr")
        repo.join("tf-config/tenants/web").mkpath
        git("mv", "tf-config/modules/a.tf", "tf-config/tenants/web/instance_a.tf")
        git("commit", "-q", "-m", "moved")
        expect(scope("infra-ci.yml", event: "pull_request")["generated"]).to eq("false") # not a merge
        git("checkout", "-q", "main")
        commit("console/b.rb")
        git("merge", "-q", "--no-ff", "-m", "merge", "pr")
        expect(scope("infra-ci.yml", event: "pull_request")["generated"]).to eq("false")
        ran(commit("tf-config/tenants/web/instance_a.tf"), *full)
        commit("tf-config/tenants/web/instance_b.tf")
        expect(scope("console-ci.yml")["generated"]).to eq("false") # a push has the full workflow
      end
    end

    it "runs the suite for a change to how CI decides or runs, in each workflow" do
      %w[console/bin/ci-scope console/bin/ci-full-result .github/actions/terraform/action.yml .github/workflows/console-ci.yml .github/workflows/infra-ci.yml].each do |file|
        pull(file)
        expect(scope(event: "pull_request")).to eq(everything), file
        expect(scope("infra-ci-full.yml", event: "pull_request").values.uniq).to eq(%w[true]), file unless file.end_with?("workflows/console-ci.yml")
        git("branch", "-qD", "pr")
      end
    end

    it "runs the suite for a console change, and when the checkout isn't a merge" do
      pull("console/app/a.rb", "tf-config/a.tf")
      expect(scope(event: "pull_request")).to eq(everything)
      git("checkout", "-q", "pr")
      expect(scope(event: "pull_request")).to eq(everything)
    end
  end

  describe "Infra CI" do
    let(:every_job) { [ "Terraform fmt and validate", "Providers without a network", "Packer validate", "Hardening role in containers", "Instance files in the inventory", "ansible-lint", "Volume scripts on real mounts", "First check, debian:13", "First check, ubuntu:26.04", "PostgreSQL moved for real, moves and restores", "PostgreSQL moved for real, kills and cancels", "PostgreSQL moved for real, size and waiting", "PostgreSQL's move cut off by a restart" ] }

    def needs(*areas) = %w[terraform packer inventory ansible real].index_with { areas.include?(_1).to_s }

    # The owner's, 2026-12-27: 23 minutes of PostgreSQL for a route.
    it "runs no real machines for a change to an instance's services and tunnel files" do
      ran(commit("README.md"), *every_job)
      [ %w[tf-config/tenants/platform/.terraform.lock.hcl tf-config/tenants/platform/instance_tunnel.services.yml tf-config/tenants/platform/instance_tunnel.tunnel.tf], # pull request 628
        %w[tf-config/tenants/platform/instance_tunnel.services.yml tf-config/tenants/platform/instance_tunnel.tunnel.tf] ].each do |files| # and 633
        commit(*files)
        expect(scope("infra-ci-full.yml")).to eq(needs("terraform", "inventory"))
        git("reset", "-q", "--hard", "HEAD^")
      end
    end

    it "counts no run as passing the real machines without each of them, nor the short check as ansible-lint's" do
      real = every_job.last(7)
      ran(commit("README.md"), *every_job)
      ran(commit("ansible/roles/postgres/tasks/main.yml"), *(every_job - [ real.last ])) # the restart's was skipped
      expect(scope("infra-ci-full.yml")).to eq(needs("real"))
      ran(commit("tf-config/tenants/web/instance_web.services.yml"), "Terraform fmt and validate", "Providers without a network", "Instance files in the inventory", *real)
      commit("docs/a.md")
      expect(scope("infra-ci-full.yml")).to eq(needs)
      commit("ansible/inventory.py")
      ran(git("rev-parse", "HEAD"), "Instance files in the inventory", *real)
      expect(scope("infra-ci-full.yml")).to eq(needs("ansible"))
    end

    it "runs the real machines for all of ansible/ and the collection's pin" do
      ran(commit("README.md"), *every_job)
      %w[ansible/roles/system_disk/files/opw-system-disk.py ansible/restore.yml ansible/tests/real_postgres_move.py ansible/ansible.cfg console/Dockerfile].each do |file|
        commit(file)
        expect(scope("infra-ci-full.yml")).to eq(needs("ansible", "real")), file
        git("reset", "-q", "--hard", "HEAD^")
      end
    end

    it "runs what reads an image's baseline: the test boot's user data, the image's own jobs and the check's tests" do
      ran(commit("README.md"), *every_job)
      { "images/check-baseline.py" => %w[terraform packer ansible], "images/baselines/ubuntu2604.yml" => %w[terraform packer ansible], "console/config/image_families.yml" => %w[ansible] }.each do |file, areas|
        commit(file)
        expect(scope("infra-ci-full.yml")).to eq(needs(*areas)), file
        git("reset", "-q", "--hard", "HEAD^")
      end
    end

    it "runs only the jobs whose files changed, each since it last passed" do
      ran(commit("images/debian13.pkr.hcl"), *every_job)
      commit("tf-config/a.tf")
      expect(scope("infra-ci-full.yml")).to eq(needs("terraform"))
      ran(git("rev-parse", "HEAD"), *every_job.first(2))
      commit("ansible/roles/docker/tasks/main.yml")
      expect(scope("infra-ci-full.yml")).to eq(needs("ansible", "real"))
      commit("tf-config/tenants/web/instance_web.services.yml")
      expect(scope("infra-ci-full.yml")).to eq(needs("terraform", "inventory", "ansible", "real"))
      commit(".github/workflows/infra-ci-full.yml")
      expect(scope("infra-ci-full.yml").values).to all(eq("true"))
    end

    it "runs Terraform's for the script cloud-init embeds, Ansible's for the scripts outside ansible/ its tests read, none for the console or other docs" do
      ran(commit("README.md"), *every_job)
      commit("console/app/a.rb")
      expect(scope("infra-ci-full.yml").values).to all(eq("false"))
      ran(commit("ansible/roles/volumes/files/opw-volume.sh"), *every_job.last(8))
      expect(scope("infra-ci-full.yml")).to eq(needs("terraform"))
      ran(git("rev-parse", "HEAD"), *every_job)
      commit("images/scripts/base.sh")
      expect(scope("infra-ci-full.yml")).to eq(needs("packer", "ansible"))
      ran(git("rev-parse", "HEAD"), *every_job)
      commit("docs/runbooks/firewall-cleanup.md")
      expect(scope("infra-ci-full.yml").values).to all(eq("false"))
      commit("docs/runbooks/firewall-cleanup/inventory.py")
      expect(scope("infra-ci-full.yml")).to eq(needs("ansible"))
    end
  end

  it "runs everything when git or gh can't be run" do
    ran(commit("console/app/a.rb"), *full)
    dir.join("empty").mkpath
    expect(scope(path: dir.join("empty").to_s)).to eq(everything)
  end

  it "names the jobs as the workflows do, so a renamed job isn't one that never passed" do
    lists.fetch("areas").each do |workflow, areas|
      jobs = YAML.safe_load_file(Rails.root.join("../.github/workflows", workflow))["jobs"].values
      areas.each_value { |area| expect(jobs.flat_map { names(_1) }).to include(*area.fetch("jobs")) }
      next unless workflow == "infra-ci-full.yml"

      # And every one an area starts, so that none can be skipped and its area count as passed.
      areas.each { |name, area| expect(jobs.select { _1["if"] == "needs.changes.outputs.#{name} == 'true'" }.flat_map { names(_1) }).to match_array(area.fetch("jobs")) }
    end
  end

  # Each file the writer may write or delete is one that the one job checks, but for those of a legacy tenant's root, which goes
  # whole: those have the full workflows too (spec/config/workflows_spec.rb has every kind of change).
  it "lists what the console generates, as its writer knows it" do
    script = 'load ARGV[0]; puts JSON.generate(CiScope::GENERATED)'
    patterns = JSON.parse(Open3.capture2(RbConfig.ruby, "-rjson", "-e", script, Rails.root.join("bin/ci-scope").to_s).first)
    generated = ->(file) { patterns.any? { File.fnmatch?(_1, file, File::FNM_PATHNAME | File::FNM_DOTMATCH) } }
    roots = %w[tf-config/projects/web tf-config/tenants/web]
    files = roots.flat_map { |root| %w[instance_web-1.tf instance_web-1.services.yml instance_web-1.tunnel.tf instance_web-1.deploy.pub instance_web-1.deploy.old volumes_web-1.tf import_web-1.tf removed_web-1.tf].map { "#{root}/#{_1}" } } +
      %w[access_control_web-1.tf backend.tf providers.tf variables.tf .terraform.lock.hcl].map { "tf-config/tenants/web/#{_1}" } +
      %w[tf-config/projects/network/access_web-1.tf tf-config/projects/network/access_tenant_web.tf tf-config/generated/tenants.tfvars tf-config/generated/ssh_keys.tfvars tf-config/generated/ssh_keys_removed.yml tf-config/generated/ssh_keys/web.tfvars]
    files.each { expect(generated.(_1)).to be(true), _1 }
    # And each of the writer's paths is among those: one it learns later fails here until the list has it.
    known = Generated.constants.flat_map { |name| (part = Generated.const_get(name)).is_a?(Module) ? [ part, *part.constants.map { part.const_get(_1) }.grep(Module) ] : [] }.uniq.filter_map { _1.const_get(:PATH, false) if _1.const_defined?(:PATH, false) }
    expect(known.size).to be >= 15
    expect(known.reject { |path| files.any? { path === _1 } }).to be_empty
    expect(files.reject { |file| known.any? { _1 === file } }).to be_empty
    %w[tf-config/projects/web/main.tf tf-config/projects/web/variables.tf tf-config/projects/network/tenants.tf tf-config/shared.tfvars tf-config/modules/vm/main.tf ansible/inventory.py].each { expect(generated.(_1)).to be(false), _1 }
  end

  # A job's name on GitHub, or one for each of its matrix's values.
  def names(job)
    key, values = job.dig("strategy", "matrix")&.first
    key ? values.map { job["name"].sub("${{ matrix.#{key} }}", _1) } : [ job["name"] ]
  end

  # The files a spec reads outside console/, where its source doesn't name them in full: a folder it reads from or copies,
  # or a path it builds. { spec => { the expression => what it reads there } }. Of a copy of ansible/, only the catalog.
  CATALOG = "ansible/roles/*/meta/console.yml".freeze
  READS = {
    "spec/bin/tf_spec.rb" => { 'Rails.root.join("../tf-config/bin")' => "tf-config/bin/*" },
    "spec/config/workflows_spec.rb" => { 'Rails.root.join("../.github/workflows", name)' => ".github/workflows/*.yml" },
    "spec/jobs/data_move_spec.rb" => { 'Rails.root.join("../ansible/roles")' => CATALOG },
    "spec/jobs/detach_jobs_spec.rb" => { 'Rails.root.join("../ansible/roles")' => CATALOG },
    "spec/jobs/online_jobs_spec.rb" => { 'Rails.root.join("../ansible/roles")' => CATALOG },
    "spec/jobs/propose_job_spec.rb" => { 'Rails.root.join("../ansible/roles")' => CATALOG },
    "spec/jobs/backup_folder_spec.rb" => { 'Rails.root.join("../ansible/roles/backup_agent")' => "ansible/roles/backup_agent/**/*" },
    "spec/jobs/service_change_jobs_spec.rb" => { 'Rails.root.join("../ansible/roles")' => CATALOG },
    "spec/jobs/service_reach_jobs_spec.rb" => { 'Rails.root.join("../ansible/roles")' => CATALOG },
    "spec/jobs/volume_change_jobs_spec.rb" => { 'Rails.root.join("../ansible/roles/#{role}/meta/console.yml")' => CATALOG },
    "spec/models/image_families_spec.rb" => { 'Rails.root.join("../images", family.template)' => "images/{,*/}*.pkr.hcl" },
    "spec/models/postgres_read_spec.rb" => { 'Rails.root.join("../ansible/sql")' => "ansible/sql/*.sql" },
    "spec/models/reboot_request_spec.rb" => { 'Rails.root.join("..").glob("tf-config/{projects,tenants}/*/instance_console.tf")' => "tf-config/{projects,tenants}/*/instance_console.tf" },
    "spec/models/service_catalog_spec.rb" => { "repo" => CATALOG, 'repo.join("ansible/roles", role)' => "ansible/roles/*/{tasks,templates,defaults,vars}/**/*" },
    "spec/models/tenant_rail_spec.rb" => { 'Rails.root.join("../tf-config", file)' => "tf-config/{modules/tenant,projects/host}/variables.tf" },
    "spec/requests/vm_requests_spec.rb" => { 'Rails.root.join("../tf-config/projects", _1)' => "tf-config/projects/{homealert,fleet,shadetree,platform}/*.tf" },
    "spec/services/generated/access_control_file_spec.rb" => { 'Rails.root.join("../tf-config/test-access-control/example")' => "tf-config/test-access-control/example/**/*" },
    "spec/services/generated/instance_file_spec.rb" => { 'Rails.root.join("../tf-config/test-instance-file/example")' => "tf-config/test-instance-file/example/**/*" },
    "spec/services/generated/moved_spec.rb" => { 'Rails.root.join("../tf-config/test-instance-file/renamed")' => "tf-config/test-instance-file/renamed/**/*" },
    "spec/services/generated/online_files_spec.rb" => { 'Rails.root.join("../tf-config/test-online/example")' => "tf-config/test-online/**/*" },
    "spec/services/generated/services_file_spec.rb" => { 'repo.join(path.sub(".services.yml", ".tf"))' => "tf-config/{projects,tenants}/*/instance_*.tf" },
    "spec/services/generated/tenant_root_spec.rb" => { 'Rails.root.join("../tf-config/test-tenant-root/example")' => "tf-config/test-tenant-root/example/**/*", 'Rails.root.join("../tf-config/test-tenant-root/rails")' => "tf-config/test-tenant-root/rails/**/*", 'Rails.root.join("../tf-config/test-tenant-root/added")' => "tf-config/test-tenant-root/added/**/*" },
    "spec/services/runs/services_sync_spec.rb" => { 'Rails.root.join("../ansible")' => CATALOG },
    "spec/support/rename_runs.rb" => { 'Rails.root.join("../ansible/roles")' => CATALOG },
    "spec/tasks/services_tasks_spec.rb" => { 'Rails.root.join("../ansible")' => CATALOG }
  }.freeze

  # [ the files and globs a spec's source names outside console/, the expressions that lead there and name none ].
  def outside(text)
    text = text.gsub(/ServiceCatalog\.new\(Rails\.root\.join\("\.\."\)\)/, "CATALOG")
    named = []
    unnamed = text.scan(/\b__dir__\b|\b__FILE__\b|File\.expand_path|Rails\.root\.(?:parent|dirname)|Rails\.root\}\/\.\.|Rails\.root *[+\/]|\b(?:File|Dir|IO|Pathname|FileUtils)(?:\.\w+[!?]?)?[( \[]+(?:"\.\.\/[^"]*"|'\.\.\/[^']*')/)
    text.scan(/Rails\.root\.join\((?=[^)]*\.\.)(?:"[^"]*"|'[^']*'|[^()"']|\([^()]*\))*\)(?:\.glob\("[^"#]+"\))?/) do |read|
      before = $~.pre_match
      path, glob = read.match(/\ARails\.root\.join\("\.\.\/([^"#]+)"\)(?:\.glob\("([^"]+)"\))?\z/)&.captures
      if path && (glob || Rails.root.join("..", path).file?) then named << [ path, glob ].compact.join("/")
      elsif read == 'Rails.root.join("..")' && (name = before[/(?:let!?\(:\w+\) \{ |\b\w+ = )\z/]&.then { _1[/:(\w+)/, 1] || _1[/\w+/] })
        # The top directory, given a name: each use of the name.
        text.scan(/(?<![\w"':.#])#{name}(?=\s*(?:[.),}\]]|$))(?:\.(?:join|glob)\((?:"[^"]*"|[^()"]|\((?:"[^"]*"|[^()"])*\))*\))?/) do |use|
          next if use == name && $~.pre_match.end_with?("relative_path_from(", "ServiceCatalog.new(")

          (literal = use[/\A\w+\.(?:join|glob)\("([^"#]+)"\)\z/, 1]) ? named << literal : unnamed << use
        end
      else unnamed << read
      end
    end
    [ named.uniq, unnamed.uniq ]
  end

  # Paths a glob stands for, one for each of its alternatives.
  def samples(glob)
    return [ glob.gsub("**/*", "x/x").gsub("**/", "x/").gsub("*", "x") ] unless (braces = glob[/\{([^}]*)\}/, 1])

    braces.split(",").flat_map { samples(glob.sub("{#{braces}}", _1)) }
  end

  # A spec that reads a file outside console/ which nothing watches would pass its pull request and fail on main later.
  it "watches every file outside console/ that a spec's source reads, and refuses a read it can't follow" do
    areas, specs = lists.values_at("areas", "specs")
    whole = areas.dig("console-ci-full.yml", "console", "paths")
    matches = ->(patterns, name) { patterns.any? { File.fnmatch?(_1, name, File::FNM_PATHNAME | File::FNM_DOTMATCH | File::FNM_EXTGLOB) } }
    expect(specs.keys.reject { Rails.root.join(_1).file? }).to be_empty

    unnamed = {}
    Rails.root.glob("spec/**/*.rb").each do |path|
      spec = path.relative_path_from(Rails.root).to_s
      next if spec == "spec/bin/ci_scope_spec.rb" # it reads the workflows, and names the others

      named, unknown = outside(path.read)
      unnamed[spec] = unknown if unknown.any?
      (named + unknown.filter_map { READS.dig(spec, _1) }).flat_map { samples(_1) }.each do |file|
        expect(matches.(whole + specs.fetch(spec, []), file)).to be(true), "#{spec} reads #{file}, which console/bin/ci-scope doesn't watch: add it to SPECS"
      end
    end
    expect(unnamed).to eq(READS.transform_values(&:keys)), "Specs read outside console/ in ways this can't follow. In READS, say what each reads:\n#{(unnamed.to_a - READS.transform_values(&:keys).to_a).to_h}"
  end

  it "follows the forms specs read by, and none silently" do
    expect(outside('Rails.root.join("../ansible/requirements.yml").read; Rails.root.join("../tf-config").glob("**/*.tf")')).to eq([ %w[ansible/requirements.yml tf-config/**/*.tf], [] ])
    expect(outside(%(let(:top) { Rails.root.join("..") }\ntop.glob("a/*"); top.join(_1); top.join("a/\#{x}"); y.relative_path_from(top); f(top)))).to eq([ %w[a/*], [ "top.join(_1)", 'top.join("a/#{x}")', "top" ] ])
    [ 'Rails.root.join("..", "docs")', 'Rails.root.join("../docs")', 'Rails.root.join("../a/#{b}")', "Rails.root.join('../docs/a.md')", 'Rails.root.join("..")', "Rails.root.parent",
      "File.expand_path", "__dir__", "Rails.root}/..", 'File.read("../docs/a.md"', "Pathname('../docs'", 'Dir["../docs/*"' ].each { expect(outside("x(#{_1})")).to eq([ [], [ _1 ] ]), _1 }
    expect(outside('Rails.root.join("app/a.rb"); "Rails.root.join"')).to eq([ [], [] ])
  end
end
