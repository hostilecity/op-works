require "rails_helper"

# Why something failed, on every page that says it did, and in mail (FAILURE-WHY; mockups why-*.html).
RSpec.describe "Why something failed", :signed_in, type: :request do
  let!(:shop) { new_tenant!("shop", posture: "public", root_written: true, interface_identifier: "opt8") }
  let!(:payments) { new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt9") }
  let!(:web) { Instance.create!(tenant: "shop", name: "web-1", address: "module.web-1.vsphere_virtual_machine.this", in_git: true, in_state: true, power_state: "on", dns_name: "web-1.example.net") }
  let!(:queue) { Instance.create!(tenant: "payments", name: "queue-1", address: "module.queue-1.vsphere_virtual_machine.this", in_git: true, in_state: true, power_state: "on", dns_name: "queue-1.example.net") }

  before do
    infrastructure_app!("example-org/infra", actor: operator)
    %i[files_match_kind files_are_generated_files].each { |check| allow_any_instance_of(ChangeRequest).to receive(check) }
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
  end

  REGISTRY_DOWN = "Error: Failed to query available provider packages\n\nCould not retrieve the list of available versions for provider hashicorp/vsphere: could not connect to registry.terraform.io: Client.Timeout exceeded".freeze
  BLOCKED = 'fatal: [queue-1.example.net]: FAILED! => {"msg": "non-zero return code", "stderr": "Get \"https://production.cloudfront.docker.com/x?Signature=abc\": dial tcp 192.0.2.7:443: i/o timeout"}'.freeze
  FULL = 'fatal: [web-1.example.net]: FAILED! => {"msg": "No space left on device"}'.freeze

  def change!(kind = "resize", root: "shop", name: "web-1", state: "failed", **rest)
    ChangeRequest.new(kind:, title: "Resize #{name}", files: [ { "write" => { "name" => name, "num_cpus" => 4, "memory_mb" => 4096, "disk_gb" => 40, "dns_zone" => "example.net", "dns_name" => name } } ], root:, state:,
                      target_path: "tf-config/tenants/#{root}/instance_#{name}#{'.services.yml' if kind == 'services'}#{'.tf' unless kind == 'services'}", **ChangeRequest.requested_by(operator), **rest).tap { _1.save!(validate: false) }
  end

  # A run as the worker leaves it when its tool failed with these lines.
  def failed!(output, change: nil, type: "propose", root: change&.root || "shop", tool: "terraform init", message: "terraform exited with status 1", summary: nil, before: 0, **parameters)
    run = Run.create!(job_type: type, root:, state: "running", started_at: 2.minutes.ago, summary:, parameters: { "change_request" => change&.id, **parameters.stringify_keys }.compact, **Run.starter_columns(operator))
    log = RunLog.new(run)
    log.console("$ #{tool}")
    log.out_lines(Array.new(before) { "line #{_1}" }) if before.positive?
    log.out(output)
    log.console("Exited with status 1.")
    log.console("Failed: #{message}")
    Runs::Why.record!(run, message, log:)
    run.finish!("failed", reason: "exit_status")
    run
  end

  def ansible!(output, name: "queue-1", **) = failed!("TASK [postgres : Stack deploy] ***\n#{output}", tool: "ansible-playbook playbook.yml --limit #{name}.example.net", message: "Ansible didn't finish on #{name} (0 unreachable, 1 failed)", **)

  def page = Nokogiri::HTML(response.body)

  def show(path)
    get path
    expect(response).to have_http_status(:ok)
    page
  end

  def text(selector) = page.at_css(selector)&.text&.squish

  describe "a change" do
    it "says why, then what was done, the next step and the tool's own line, with the log open where it says so" do
      change = change!(failure: "terraform exited with status 1", touch_recorded: true)
      run = failed!(REGISTRY_DOWN, change:)
      show(change_request_path(change))
      expect(text("#change_notice .now")).to eq("The console can't reach registry.terraform.io.")
      expect(text("#change_notice .done")).to eq("Nothing was done. Make it again in a few minutes.")
      expect(text("#change_notice .said")).to start_with("Terraform could not connect to registry.terraform.io")
      expect(page.at_css("#change_notice .why")).to be_nil
      expect(page.at_css("#change_notice a:contains('View log')")["href"]).to eq(run_path(run, line: run.why.line, anchor: "log_line_#{run.why.line}"))
    end

    it "links to where it is put right, and says the same in the bell and on the Overview" do
      change = change!("services", root: "payments", name: "queue-1", failure: "Ansible didn't finish on queue-1 (0 unreachable, 1 failed)", touch_recorded: true, touched_at: 1.minute.ago, merge_sha: "c" * 40, merged_at: 2.minutes.ago,
                       approved_plan_hash: "f" * 64, approved_head_sha: "e" * 40, approved_at: 3.minutes.ago)
      change.update_columns(apply_run_id: ansible!(BLOCKED, change:, type: "service_apply").id)
      show(change_request_path(change))
      expect(text("#change_notice .done")).to eq("It failed partway, so queue-1 may be partly changed. Check that payments allows it, then try again.")
      expect(page.at_css("#change_notice .done a")["href"]).to eq("/tenants/payments?drawer=outbound&tab=access")
      OpnsenseAlias.create!(name: "CloudFront", alias_type: "network", entries: 3, seen_at: Time.current)
      allow_any_instance_of(ChangeRequest).to receive(:reach_opened?).and_return(true) # its rules were applied before it failed
      show(change_request_path(change))
      expect(page.at_css("#change_notice .done a")["href"]).to start_with("/tenants/payments?").and include("CloudFront", "drawer=outbound")
      expect(page.css("#change_notice > p").map { _1["class"] || _1["id"] }.first(3)).to eq(%w[now done done])
      expect(page.css("#change_notice .done").last["id"]).to eq("reach_stays")
      expect(text(".bell-panel")).to include("queue-1 can't reach production.cloudfront.docker.com")
      expect(response.body).not_to include("Signature")
      show(root_path)
      expect(text("#needs_you")).to include("queue-1 can't reach production.cloudfront.docker.com")
    end

    it "keeps first what state something was left in, and all the console said besides how the tool ended" do
      gone = "web-1 is gone: the apply destroyed it and didn't create the new instance (terraform exited with status 1). Its volumes are kept, detached."
      change = change!("rebuild", failure: gone, touch_recorded: true, touched_at: 1.minute.ago, merge_sha: "c" * 40, merged_at: 2.minutes.ago)
      failed!("Error: something new", change:, type: "apply", message: gone)
      show(change_request_path(change))
      expect(text("#change_notice .now")).to start_with("The rebuild stopped after the old instance was removed.")
      expect(text("#change_notice .done")).to start_with("web-1 is gone: the apply destroyed it and didn't create the new instance. Its volumes are kept, detached.")
    end

    it "says it for one that waits for approval again, and leaves a later failure's words alone" do
      change = change!(state: "waiting_for_approval", plan_hash: "f" * 64, head_sha: "e" * 40, base_sha: "d" * 40, pr_number: 4, failure: "main couldn't be planned (terraform plan exited with status 1): nothing was merged", touch_recorded: true)
      failed!(REGISTRY_DOWN, change:, type: "apply", tool: "terraform plan", message: "main couldn't be planned (terraform plan exited with status 1): nothing was merged")
      show(change_request_path(change))
      expect([ text("#change_notice .now"), text("#change_notice .done") ]).to eq([ "The console can't reach registry.terraform.io.", "Main couldn't be planned: nothing was merged. Try again in a few minutes." ])
      change.update_columns(failure: "Someone pushed to its branch")
      show(change_request_path(change))
      expect(text("#change_notice .now")).to eq("Someone pushed to its branch")
    end
  end

  it "keeps no secret the run was given in what a change says" do
    job = Runs::ApplyJob.new
    run = Run.create!(job_type: "apply", root: "shop", parameters: {}, state: "running", **Run.starter_columns(operator))
    job.instance_variable_set(:@run_log, RunLog.new(run, secrets: { "KEY_NAME" => "correct-horse" }))
    error = Runs::Failure.new("exit_status", "copy failed for correct-horse")
    failed, waits = %w[web-1 web-2].map { |name| change!(name:, state: "proposing", failure: nil) }
    expect { job.send(:failing_change, failed, from: "proposing") { raise error } }.to raise_error(Runs::Failure)
    allow(waits).to receive(:update!) { |values| waits.update_columns(failure: values[:failure]) } # its files are only a stand-in
    expect { job.send(:refuse_unmerged!, waits, error.message) }.to raise_error(Runs::Failure)
    expect([ failed, waits ].map { _1.reload.failure }).to eq([ "copy failed for [KEY_NAME]" ] * 2)
  end

  describe "a run" do
    it "says why, and its change's page has the next step" do
      change = change!(failure: "terraform exited with status 1", touch_recorded: true)
      run = failed!(REGISTRY_DOWN, change:)
      show(run_path(run))
      expect(text("#run_failure strong")).to eq("The console can't reach registry.terraform.io.")
      expect(page.css("#run_failure small").map { _1.text.squish }).to match([ "Nothing was done.", start_with("Terraform could not connect") ])
      expect(text("#run_details")).to include("Failed withterraform exited with status 1")
    end

    it "of its own has the next step itself, and what it said besides" do
      said = "The restore didn't finish: 0 unreachable, 1 failed; the new database x was dropped."
      run = failed!("TASK [Restore] ***\n#{FULL}", type: "restore", tool: "ansible-playbook restore.yml --limit web-1.example.net", message: said, summary: said, tenant: "shop", instance: "web-1")
      show(run_path(run))
      expect(text("#run_failure strong")).to eq("web-1's disk is full.")
      expect(text("#run_failure small")).to eq("The restore didn't finish; the new database x was dropped. Grow its disk, then try again.")
      expect(page.at_css("#run_failure a")["href"]).to eq(instance_path(web, tab: "disks"))
      expect(page.at_css("#run_result")).to be_nil
      web.destroy!
      show(run_path(run))
      expect(page.at_css("#run_failure a")).to be_nil # nowhere to grow it any more
    end

    it "sends a refused sign-in to its integration, and says when a task's output is hidden" do
      show(run_path(failed!("Error: Authentication error (10000)", type: "plan")))
      expect(page.at_css("#run_failure a")["href"]).to eq(edit_integration_path("cloudflare"))
      show(run_path(ansible!('fatal: [queue-1.example.net]: FAILED! => {"censored": "the output has been hidden", "changed": false}', root: "payments", type: "service_check", tenant: "payments", instance: "queue-1")))
      expect(text("#run_failure .said")).to eq("Its output is hidden, as it could hold a password.")
    end

    it "opens its log at the line asked for, even one long before the end" do
      stub_const("RunsController::LOG_TAIL", 20)
      stub_const("RunsController::BEFORE", 5)
      run = failed!("Error: something new#{"\nafter" * 40}", type: "plan", before: 50)
      line = run.why.line
      show(run_path(run))
      expect([ page.at_css(".log-at"), page.css("[role=log] li").size ]).to eq([ nil, 20 ])
      show(run_path(run, line:))
      expect(text("#log_line_#{line}")).to eq("Error: something new")
      expect(page.at_css("[data-log-scroll-at-value]")["data-log-scroll-at-value"]).to eq("log_line_#{line}")
      expect(text(".run-log")).to include("earlier lines not shown.").and include("later lines not shown. Show the end")
      show(run_path(run, line: "99999"))
      expect(page.at_css(".log-at")).to be_nil
      show(run_path(run, line: "x"))
      expect(page.css("[role=log] li").size).to eq(20)
    end

    it "is called by why it failed on Activity" do
      failed!(REGISTRY_DOWN, type: "plan", root: "shop")
      show(other_activity_path)
      expect(response.body).to include("The console can&#39;t reach registry.terraform.io")
    end
  end

  describe "a mail" do
    include ActiveJob::TestHelper
    it "has the reason and the next step, and nothing the tool said" do
      stub_const("ENV", ENV.to_h.merge("ALERT_EMAIL" => "jane@example.com"))
      InstanceService.create!(tenant: "shop", name: "web-1", state: "generated", services: { "backup_agent" => { "method" => "pg_dump" } }, commit_sha: "a" * 40, synced_at: Time.current)
      run = failed!("TASK [Restore] ***\n#{FULL}", type: "restore_test", tool: "ansible-playbook restore_test.yml --limit web-1.example.net", message: "The restore test didn't finish: 0 unreachable, 1 failed.", tenant: "shop", instance: "web-1")
      %w[restore_test status].each { |kind| BackupCheck.create!(tenant: "shop", name: "web-1", kind:, state: "failed", summary: "It didn't finish: 0 unreachable, 1 failed.", problems: [], checked_at: Time.current, run:) }
      Alerts::CheckJob.perform_now
      test, status = ActionMailer::Base.deliveries.last(2).sort_by { _1.subject.include?("restore") ? 0 : 1 }.map { _1.body.to_s }
      expect(test).to include("web-1's disk is full. The live databases weren't touched.").and include("Grow its disk, then run the test again.")
      expect(status).to include("web-1's disk is full. Grow its disk, then try again.")
      [ test, status ].each { |body| expect(body).not_to match(/No space left|unreachable/) }
    end
  end

  it "is what a failed image build says too, and an older one keeps its words" do
    run = failed!("Error: Post \"https://esxi.example.net/sdk\": dial tcp 192.0.2.4:443: i/o timeout", type: "image_build", root: nil, tool: "packer build .", message: "packer build exited with status 1", image: "debian13")
    image = Image.new(family: "debian13", version: "debian13-2026-w50", state: "failed", build_run: run, failure: "packer build exited with status 1: the install didn't finish. Its screen showed why")
    expect(image.failed_because).to eq("The console can't reach esxi.example.net. The install didn't finish. Its screen showed why.")
    image.build_run = Run.new(state: "failed", job_type: "image_build")
    expect(image.failed_because).to eq("packer build exited with status 1: the install didn't finish. Its screen showed why")
  end
end
