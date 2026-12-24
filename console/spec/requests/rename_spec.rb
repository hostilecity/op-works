require "rails_helper"

# Rename on the Settings tab, and a rename's page in every state (INSTANCE-RENAME, FR-2.3; mockups settings-rename*.html and
# change-rename-*.html). What it refuses is rename_request_spec.rb's; its run, rename_jobs_spec.rb's.
RSpec.describe "Rename", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let!(:totp_secret) { enrol_second_factor(operator).first }
  let!(:shop) { new_tenant!("shop", root_written: true, vlan_id: 2701, subnet: "10.27.192.0/28") }
  let!(:web) { rename_instance! }

  before do
    infrastructure_app!("hostilecity/op-works", actor: operator)
    vm_access!
  end

  def page = Nokogiri::HTML(response.body)

  def text(selector) = page.at_css(selector)&.text&.squish

  def settings(instance = web, **) = get(instance_path(instance.reload, tab: "settings", **))

  def show(change)
    get change_request_path(change)
    expect(response).to have_http_status(:ok)
  end

  def shown?(selector) = page.at_css(selector)&.then { !_1.key?("hidden") }

  # A tunnel's route to it and a rule on it.
  def used!
    services!("shop", "edge-1", tunnel_services(route("app.example.net", "web-1")))
    rules!
  end

  def waits!(change, plan)
    change.waiting_on!(plan_run: run!(change, "propose", summary: plan.summary), plan:, head_sha: "b" * 40, base_sha: "a" * 40, summary: Runs::ChangeSummary.for(change, plan))
    change
  end

  def run!(change, type = "apply", state: "succeeded", **)
    Run.create!(job_type: type, state:, root: change.root, parameters: { "root" => change.root, "change_request" => change.id }, started_at: 5.minutes.ago, failure_reason: ("error" if state == "failed"),
                finished_at: (1.minute.ago unless state == "running"), **Run.starter_columns(operator), **)
  end

  def approved = { approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40, approved_at: Time.utc(2026, 12, 22, 11, 8), approved_by_label: "jane@example.com" }

  def merged = { merge_sha: "c" * 40, merged_at: 4.minutes.ago, touched_at: 3.minutes.ago }

  # The rename in a state its run left it in, with the steps it took: { name => state }.
  def stands!(change, state, steps: {}, **attributes)
    run = run!(change, state: { "applying" => "running", "applied" => "succeeded", "failed" => "failed" }.fetch(state))
    change.update_columns(state:, apply_run_id: run.id, **approved, **attributes)
    steps.each { |name, at| ChangeStep.create!(change_request: change, apply_run: run, run:, name:, state: at, started_at: 4.minutes.ago, finished_at: (3.minutes.ago if at == "done"), first_line: 1, last_line: (1 if at == "done")) }
    change
  end

  # As its records are once vSphere and DNS have the new name.
  def renamed! = web.update!(name: "shop-1", address: "module.shop-1", dns_name: "shop-1-vm.example.net", file_values: rename_values("shop-1"))

  def steps = page.css("#change_steps li").map { _1.at_css(".nm").text.squish }

  describe "the Name card" do
    it "comes first, with the name, the DNS name and Rename" do
      settings
      expect(page.css(".settings > section").first["id"]).to eq("rename")
      expect(text("#rename .setting-state")).to eq("web-1 · web-1-vm.example.net")
      expect(page.at_css("#rename_open")["href"]).to eq(instance_path(web, tab: "settings", dialog: "rename"))
      expect(page.at_css("#rename_dialog")).to be_nil
    end

    it "gives a short reason in place of Rename" do
      web.update!(power_state: "off")
      settings(dialog: "rename")
      expect(text("#rename_blocked")).to eq("Powered off: start it first")
      expect(page.at_css("#rename_dialog")).to be_nil # not offered, so not opened
      web.update!(power_state: "on")
      services!("shop", "web-1", { "github_runner" => {} })
      settings
      expect(text("#rename_blocked")).to eq("Remove GitHub runner first")
      expect(page.at_css("#rename_blocked a")["href"]).to eq(instance_path(web, tab: "github_runner"))
    end

    it "opens with today's names, its lines hidden and the reasons it can have left out" do
      settings(dialog: "rename")
      expect(text("#rename_dialog h2")).to eq("Rename web-1")
      expect(page.css("#rename_dialog .fld").map { _1["value"] }).to eq(%w[web-1 web-1-vm])
      expect(text("#rename_dialog .svc-f:nth-of-type(2)")).to include(".example.net")
      expect([ shown?("#rename_keeps"), shown?("#rename_stops"), shown?("#rename_interrupts") ]).to eq([ false, false, nil ])
    end

    it "opens a change, which the other settings wait for" do
      post rename_instance_path(web), params: { rename_request: { name: " Shop-1 ", dns_label: "" } }
      change = ChangeRequest.find_by!(kind: "rename")
      expect(response).to redirect_to(change_request_path(change))
      expect(flash[:notice]).to eq("Renaming web-1 to shop-1. It needs your approval once it is ready.")
      expect(change).to have_attributes(renamed_from: "web-1", instance_name: "shop-1", dns_to: "shop-1-vm.example.net")
      settings
      expect(text("#rename_state")).to eq("Renaming to shop-1… getting ready Details")
      expect(page.css("#resize_blocked, #rebuild_blocked, #move_blocked, #retire_blocked").map { _1.text.squish }).to eq([ "After the rename" ] * 4)
      change.update_columns(state: "waiting_for_approval")
      settings
      expect(text("#rename_state")).to eq("Rename is ready for your approval Review")
    end

    it "shows a refused form again, with the reason under its field and every line that applies" do
      used!
      rename_instance!("db-1", values: rename_values("db-1", "volumes" => [], "mac_address" => "00:50:56:00:00:09"))
      post rename_instance_path(web), params: { rename_request: { name: "db-1", dns_label: "shop-1-vm" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(text("#rename_request_name_error")).to eq("db-1 is already an instance in shop")
      expect(page.css("#rename_dialog .fld").map { [ _1["value"], _1["aria-invalid"], _1.key?("autofocus") ] }).to eq([ [ "db-1", "true", true ], [ "shop-1-vm", nil, false ] ])
      expect(text("#rename_keeps")).to eq("web-1 keeps running, with the same address, data and backups.")
      expect(text("#rename_interrupts")).to eq("app.example.net and access rules for web-1 are interrupted briefly.")
      expect(text("#rename_stops")).to eq("web-1-vm.example.net stops working right away. Update anything that uses it, such as deploy settings and GitHub variables.")
      expect([ shown?("#rename_keeps"), shown?("#rename_interrupts"), shown?("#rename_stops") ]).to all(be(true))

      post rename_instance_path(web), params: { rename_request: { name: "shop-1", dns_label: "db-1-vm" } }
      expect(text("#rename_request_dns_label_error")).to eq("db-1-vm.example.net already exists")
      post rename_instance_path(web), params: { rename_request: { name: "web-1", dns_label: "web-1-vm" } }
      expect(text("#rename_problems")).to eq("That is its name already.")
      post rename_instance_path(web), params: { rename_request: "x" }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "says in the dialog what blocks it since it was opened" do
      web.update!(power_state: "off")
      post rename_instance_path(web), params: { rename_request: { name: "shop-1" } }
      expect(text("#rename_dialog .notice-alert")).to eq("Nothing was done. Powered off: start it first.")
      expect(page.at_css("#rename_dialog button[type=submit]")).to be_nil
    end

    it "says that nothing changed when it didn't start, and Retry opens it filled in" do
      change = rename_change!(web, name: "shop-1", dns_label: "store", state: "failed", failure: "store.example.net already has a DNS record in Cloudflare")
      settings
      expect(text("#rename_state .msg")).to eq("The rename didn't start. web-1 is unchanged. Details")
      expect(page.at_css("#rename_open").text).to eq("Retry")
      settings(dialog: "rename")
      expect(page.css("#rename_dialog .fld").map { _1["value"] }).to eq(%w[shop-1 store])
      expect(change.reload).to be_failed
    end

    it "follows it past its merge, under the name it has by then, and goes on from what is left" do
      used!
      change = stands!(rename_change!(web), "applying", **merged)
      settings
      expect(text("#rename_state")).to eq("Renaming to shop-1… Details")
      [ [ "renamed", {}, "Renaming… access rules" ], [ "rules_updated", { "tunnels" => [ %w[shop edge-1] ], "hostname" => "web-1" }, "Renaming… public hostnames" ],
        [ "rules_updated", { "hostname" => "web-1" }, "Renaming… hostname" ], [ "hostnames_moved", { "hostname" => "web-1" }, "Renaming… hostname" ] ].each do |step, what, words|
        renamed!
        change.update_columns(rename_step: step, rename_facts: change.rename_facts.merge("left" => what))
        settings
        expect([ text("#rename .setting-state"), text("#rename_state") ]).to eq([ "shop-1 · shop-1-vm.example.net", "#{words} Details" ])
      end

      left = ->(**what) { change.update_columns(state: "applied", rename_step: "done", rename_facts: change.rename_facts.merge("left" => what.deep_stringify_keys)) }
      tunnels = { tunnels: [ %w[shop edge-1] ] }
      { { hostname: "web-1" } => "Renamed, but its hostname is still web-1.", tunnels => "Renamed, but app.example.net may not work.",
        { **tunnels, hostname: "web-1" } => "Renamed, but app.example.net may not work and its hostname is still web-1." }.each do |what, words|
        left.(**what)
        settings
        expect(text("#rename_state .msg")).to eq("#{words} Details")
        expect(page.at_css("#rename_retry")["action"]).to eq(retry_rename_change_request_path(change))
        expect(page.css("#resize_open, #retire_open").size).to eq(2) # nothing waits for it
      end
      change.update_columns(state: "failed", rename_step: "renamed", rename_facts: change.rename_facts.except("left"))
      settings
      expect(text("#rename_state .msg")).to eq("Renamed, but its access rules may not work. Details")
      expect(page.at_css("#rename_retry")["action"]).to eq(plan_again_change_request_path(change))
      web.update!(name: "web-1", address: "module.web-1")
      change.update_columns(rename_step: nil)
      settings
      expect(text("#rename_state .msg")).to eq("The rename stopped partway, and web-1 may be renamed only in part. Details")
    end

    it "says it plainly when only the DNS name changes" do
      change = stands!(rename_change!(web, name: "web-1", dns_label: "store"), "applying", **merged)
      settings
      expect(text("#rename_state")).to eq("Changing its DNS name… Details")
      change.update_columns(rename_step: "renamed")
      settings
      expect(text("#rename_state")).to eq("Changing its DNS name… access rules Details")
      change.update_columns(state: "failed")
      settings
      expect(text("#rename_state .msg")).to eq("It has its new DNS name, but its access rules may not work. Details")
      change.update_columns(state: "proposing", rename_step: nil)
      settings
      expect(text("#rename_state")).to eq("Changing its DNS name… getting ready Details")
    end

    it "says nothing of a rename that is done, nor of what failed under the name before it" do
      ChangeRequest.create!(root: "shop", title: "Resize shop-1", kind: "resize", state: "failed", files: [ { "write" => rename_values("shop-1") } ], **ChangeRequest.requested_by(operator))
      stands!(rename_change!(web), "applied", rename_step: "done", **merged)
      renamed!
      settings
      expect(page.css(".setting-foot")).to be_empty
      expect(page.at_css("#rename_open").text).to eq("Rename")
    end
  end

  describe "its page" do
    let(:change) do
      used!
      rename_change!(web)
    end

    def plans = Runs::CombinedPlan.new("shop" => rename_plan, "network" => rename_rules_plan)

    it "says both names, what stops and what is interrupted, with Technical details open and Approve under it" do
      waits!(change, plans)
      show(change)
      expect([ text("h1"), text("#change_status") ]).to eq([ "Rename web-1 to shop-1", "Needs you" ])
      expect(page.css("#change_story .chg-rows > div, #change_story .chg-diff").map { _1.text.squish }).to eq([ "Name web-1 →becomes shop-1", "DNS name web-1-vm.example.net →becomes shop-1-vm.example.net" ])
      expect(page.css(".chg-effects li").map { _1.text.squish }).to eq([ "web-1-vm.example.net stops working right away", "app.example.net and access rules for web-1 are interrupted briefly", "Nothing else changes" ])
      expect(page.at_css("#technical_details")).to have_attribute("open")
      expect(page.at_css("#approve_change button[type=submit]").text).to eq("Approve")
      expect(page.at_css("#reject_change")).to be_present
      expect(page.css("#technical_details .fl li").size).to eq(change.paths.size)
    end

    it "is approved with one code, unless something stops it now" do
      waits!(change, plans)
      web.update!(power_state: "off")
      show(change)
      expect(text("#change_notice .now")).to include("web-1 is powered off")
      expect(page.at_css("#approve_change")).to be_nil
      post approve_change_request_path(change), params: { plan_hash: change.plan_hash, second_factor_code: totp_code(totp_secret) }
      expect(flash[:alert]).to start_with("Nothing was approved: web-1 is powered off")
      web.update!(power_state: "on")
      post approve_change_request_path(change), params: { plan_hash: change.plan_hash, second_factor_code: totp_code(totp_secret) }
      expect(change.reload).to be_applying
    end

    it "can't be rejected once it is merged, when it waits again for what is left" do
      waits!(change, plans)
      change.update_columns(rename_step: "renamed", **merged)
      show(change)
      expect(page.at_css("#approve_change")).to be_present
      expect(page.at_css("#reject_change")).to be_nil
    end

    it "lists its steps, only those with something to do" do
      stands!(change, "applying", steps: { "final_checks" => "done", "rename_instance" => "running" }, **merged)
      show(change)
      expect(text("h1")).to eq("Renaming web-1 to shop-1")
      expect(steps).to eq([ "Done: Final checks", "In progress: Change its name and DNS name", "Not started: Update access rules", "Not started: Point app.example.net at its new name", "Not started: Change its hostname" ])

      change.update_columns(state: "rejected", merge_sha: nil, merged_at: nil)
      dns = stands!(rename_change!(web, name: "web-1", dns_label: "store"), "applying", **merged)
      dns.update_columns(rename_facts: dns.rename_facts.merge("hostnames" => %w[a.example.net b.example.net]))
      ChangeStep.create!(change_request: dns, apply_run: dns.apply_run, run: dns.apply_run, name: "final_checks", state: "running", started_at: Time.current, first_line: 1)
      show(dns)
      expect(text("h1")).to eq("Changing web-1's DNS name to store.example.net")
      expect(steps.drop(1)).to eq([ "Not started: Change its DNS name", "Not started: Update access rules", "Not started: Point its hostnames at its new name" ])
    end

    it "says what is true wherever it stopped, with one way on" do
      done = { "final_checks" => "done" }
      [ [ nil, "rename_instance", "Couldn't change web-1's name and DNS name", "web-1 keeps running, and may already have its new name in vSphere and its new DNS name. web-1-vm.example.net may have stopped working." ],
        [ "renamed", "rename_rules", "Couldn't update access rules", "web-1 is shop-1 now. Access rules for it may not work until this is finished." ] ].each do |step, stopped, headline, now|
        stands!(change, "failed", steps: done.merge(stopped => "failed"), rename_step: step, failure: "it stopped", **merged)
        show(change)
        expect([ text("h1"), text("#change_status"), text("#change_notice .now"), text("#change_notice .why") ]).to eq([ headline, "Needs attention", now, "it stopped" ])
        expect(page.css("#change_notice form").map { _1["action"] }).to eq([ plan_again_change_request_path(change) ])
        expect(text("#change_notice .chg-small")).to eq("Checks it again, then asks you to approve.")
      end
    end

    # Applied, with something left.
    def left!(**what)
      change # made under its old name
      renamed! unless web.reload.name == "shop-1"
      took = { "final_checks" => "done", "rename_instance" => "done", "rename_rules" => "done", "rename_hostnames" => what[:tunnels] ? "failed" : "done", "rename_hostname" => what[:hostname] ? "failed" : "done" }
      stands!(change, "applied", steps: took, rename_step: "done", failure: "why it didn't", rename_facts: change.rename_facts.merge("left" => what.deep_stringify_keys), **merged)
      change.apply_run.update_columns(state: "failed", failure_reason: "check_failed")
      change
    end

    it "says what is left of one that is applied, and tries only that again, without a code" do
      tunnels = { tunnels: [ %w[shop edge-1] ] }
      [ [ tunnels, "Couldn't point app.example.net at its new name", "web-1 is shop-1 now, but app.example.net may not work until this is finished.", "Only updates the tunnel." ],
        [ { **tunnels, hostname: "web-1" }, "Couldn't point app.example.net at its new name", "web-1 is shop-1 now, but app.example.net may not work until this is finished, and shop-1 still calls itself web-1.", "Does what is left." ],
        [ { hostname: "web-1" }, "Couldn't change shop-1's hostname", "The rename is done everywhere but on the instance itself, which still calls itself web-1.", "Only changes the hostname." ] ].each do |what, headline, now, small|
        left!(**what)
        show(change)
        expect([ text("h1"), text("#change_status"), text("#change_notice .now"), text("#change_notice .why") ]).to eq([ headline, "Needs attention", now, "why it didn't" ])
        expect(page.css("#change_notice form").map { _1["action"] }).to eq([ retry_rename_change_request_path(change) ])
        expect(text("#change_notice .chg-small")).to eq(small)
        expect(page.at_css("#rename_done")).to be_nil
      end
      get root_path
      expect(response.body).to include("Rename web-1 to shop-1")
      [ tenant_path("shop", tab: "activity"), activity_path(type: "instances", status: "needs_attention"), activity_path(instance: "shop/shop-1") ].each do |list|
        get list
        expect(page.css(".acts > li, .list > .tn").map { _1.text.squish }).to include(a_string_including("Rename web-1 to shop-1", "Couldn't change shop-1's hostname"))
      end

      post retry_rename_change_request_path(change)
      expect(response).to redirect_to(change_request_path(change))
      expect(flash[:notice]).to eq("Trying again.")
      expect(change.reload).to be_applying
      goes_on!
      show(change)
      expect(steps).to eq([ "In progress: Final checks", "Done: Change its name and DNS name", "Done: Update access rules", "Done: Point app.example.net at its new name", "Not started: Change its hostname" ])
      post retry_rename_change_request_path(change)
      expect(flash[:alert]).to eq("Nothing was started. This page says where the rename stands.")
    end

    it "doesn't mention a hostname that is the name it has, renamed back" do
      tunnels = { tunnels: [ %w[shop edge-1] ] }
      { { hostname: "shop-1" } => [ "The rename is done everywhere but on the instance itself.", "Renamed, but its hostname isn't finished. Details" ],
        { **tunnels, hostname: "shop-1" } => [ "web-1 is shop-1 now, but app.example.net may not work until this is finished.", "Renamed, but app.example.net may not work. Details" ] }.each do |what, (now, card)|
        left!(**what)
        show(change)
        expect(text("#change_notice .now")).to eq(now)
        settings
        expect(text("#rename_state .msg")).to eq(card)
      end
    end

    it "is still one that needs attention when a Try again ended before its first step" do
      left!(tunnels: [ %w[shop edge-1] ], hostname: "web-1")
      ended = { "the integration's gone" => -> { Runs::ApplyJob.perform_now(change.apply_run_id) },
                "the worker is lost" => -> { change.apply_run.update_columns(state: "running", started_at: 1.hour.ago, heartbeat_at: 1.hour.ago) && Runs.recover_interrupted! } }
      Integration.where(provider: "vm_access").destroy_all
      ended.each_value do |ends|
        expect(change.reload.retry_rename!(actor: operator)).to be(true)
        ends.call
        expect(change.reload).to have_attributes(state: "applied", rename_left?: true)
        expect(change.steps.where(apply_run_id: change.apply_run_id)).to be_empty
        expect(ChangePage.needing_attention.map(&:change)).to include(change)
        show(change)
        expect([ text("#change_status"), text("#change_notice .now") ]).to eq([ "Needs attention", "web-1 is shop-1 now, but app.example.net may not work until this is finished, and shop-1 still calls itself web-1." ])
        expect(steps).to include("Not started: Point app.example.net at its new name", "Not started: Change its hostname", "Done: Change its name and DNS name")
        expect(page.css("#change_notice form").map { _1["action"] }).to eq([ retry_rename_change_request_path(change) ])
        get root_path
        expect(response.body).to include("Rename web-1 to shop-1")
      end
    end

    it "shows that it is being rejected, with nothing to press, until GitHub has answered" do
      change.update_columns(state: "waiting_for_approval", pr_number: 42, plan_hash: "x", head_sha: "b" * 40, base_sha: "a" * 40)
      post reject_change_request_path(change)
      expect(flash[:notice]).to eq("Rejecting: a worker run closes its pull request on GitHub first.")
      show(change)
      expect(page.text).to include("Rejecting…")
      expect(page.css("#approve_change, #reject_change")).to be_empty
    end

    # The run of a retry, at its first step.
    def goes_on!
      change.reload.apply_run.update_columns(state: "running", started_at: Time.current)
      ChangeStep.create!(change_request: change, apply_run: change.apply_run, run: change.apply_run, name: "final_checks", state: "running", started_at: Time.current, first_line: 1)
    end

    it "lists what was done in its order when only a tunnel is tried again, and a step that a lost worker never took" do
      left!(tunnels: [ %w[shop edge-1] ]).retry_rename!(actor: operator)
      goes_on!
      show(change)
      expect(steps.drop(3)).to match_array([ "Not started: Point app.example.net at its new name", "Done: Change its hostname" ])

      stands!(change, "applied", steps: { "final_checks" => "done" }, rename_step: "done", rename_facts: change.rename_facts.merge("left" => { "hostname" => "web-1" }), **merged)
      show(change)
      expect(steps.last).to eq("Not started: Change its hostname")
      expect(text("h1")).to eq("Couldn't change shop-1's hostname")
      expect(page.at_css("#change_notice form")["action"]).to eq(retry_rename_change_request_path(change))
    end

    it "says why it can't be tried again now, and is done once something else settled it" do
      left!(hostname: "web-1")
      open = ChangeRequest.create!(root: "shop", title: "Resize shop-1", kind: "resize", state: "waiting_for_approval", files: [ { "write" => rename_values("shop-1") } ], **ChangeRequest.requested_by(operator))
      show(change)
      expect(page.at_css("#change_notice form")).to be_nil
      expect(text("#change_notice .chg-small")).to eq("Change ##{open.id} is open: finish it first.")
      post retry_rename_change_request_path(change)
      expect(flash[:alert]).to eq("Nothing was started. Change ##{open.id} is open: finish it first.")
      open.update_columns(state: "rejected")

      ChangeRequest.settle_renames!(rebuilt: %w[shop shop-1])
      show(change.reload)
      expect([ text("h1"), text("#change_status") ]).to eq([ "Renamed web-1 to shop-1", "Done" ])
      expect(steps.last).to eq("Done: Change its hostname")
    end

    it "has nothing left to do once the instance was retired, or moved" do
      left!(hostname: "web-1")
      later = ChangeRequest.create!(root: "shop", title: "Retire shop-1", kind: "retire", state: "applied", files: [ { "delete" => "tf-config/tenants/shop/instance_shop-1.tf" } ], merge_sha: "d" * 40, merged_at: Time.current, **ChangeRequest.requested_by(operator))
      show(change)
      expect(text("#change_notice .now")).to eq("shop-1 is gone, so there's nothing left to do here.")
      later.update_columns(kind: "move", source_root: "shop", root: "ci", target_path: "tf-config/tenants/ci/instance_shop-1.tf")
      show(change)
      expect(text("#change_notice .now")).to eq("shop-1 moved since, so this can't be tried again.")
      expect(page.at_css("#change_notice form")).to be_nil
    end

    it "says once done what the console can't change, and links to its fleet-cmdb host only with the fleet agent" do
      Integration.transaction { Integration.for("fleet_cmdb").change!(settings: { url: "https://fleet.example.lan", dashboard_url: "https://fleet.example.com" }, secret: "svc_#{'a' * 20}.#{'s' * 43}", actor: operator) }
      stands!(change, "applied", steps: { "final_checks" => "done" }, rename_step: "done", **merged)
      renamed!
      show(change)
      expect(text("h1")).to eq("Renamed web-1 to shop-1")
      expect(text("#rename_done")).to eq("Update anything that still uses web-1-vm.example.net. The console can't see it in deploy settings, GitHub variables or SSH settings.")
      services!("shop", "shop-1", { "fleet_agent" => {} })
      show(change)
      expect(page.at_css("#rename_done a")["href"]).to eq("https://fleet.example.com/?q=web-1")
      expect(text("#rename_done a")).to start_with("Rename its host in fleet-cmdb ↗")
    end

    it "says nothing is left once done when only the name changed" do
      web.update!(file_values: rename_values("web-1", "dns_name" => "store"), dns_name: "store.example.net")
      only = stands!(rename_change!(web, name: "shop-1", dns_label: "store"), "applied", rename_step: "done", **merged)
      show(only)
      expect(page.at_css("#rename_done")).to be_nil
    end

    it "lists a renamed instance's file written again to free its old name" do
      again = ChangeRequest.create!(root: "shop", title: "Request db-1 in shop", files: [ { "write" => rename_values("db-1", "volumes" => []) } ], unmoved_files: [ { "path" => "tf-config/tenants/shop/instance_shop-1.tf", "content" => "x" } ], **ChangeRequest.requested_by(operator))
      show(again)
      expect(page.css("#technical_details .fl li").map { _1.text.squish }).to eq([ "tf-config/tenants/shop/instance_db-1.tf generated", "tf-config/tenants/shop/instance_shop-1.tf generated" ])
    end
  end

  describe "the form, by itself" do
    # What a browser without the script posts: every field as the page has it, but for those typed.
    def form_of(**typed)
      fields = page.css("#rename_dialog input[name^='rename_request']").to_h { [ _1["name"][/\[(\w+)\]/, 1].to_sym, _1["value"].to_s ] }
      { rename_request: fields.merge(typed) }
    end

    it "follows the name without the script, whose sign that the DNS name was edited is missing" do
      settings(dialog: "rename")
      post rename_instance_path(web), params: form_of(name: "db_1")
      expect(page.css("#rename_dialog .fld").map { _1["value"] }).to eq(%w[db_1 db_1-vm])
      post rename_instance_path(web), params: form_of(name: "shop-1")
      expect(ChangeRequest.find_by!(kind: "rename").dns_to).to eq("shop-1-vm.example.net")
    end

    it "keeps today's DNS name when the script says it was edited to it, and one typed without it" do
      settings(dialog: "rename")
      post rename_instance_path(web), params: form_of(name: "shop-1", dns_edited: "1")
      kept = ChangeRequest.find_by!(kind: "rename")
      expect(kept.dns_to).to eq("web-1-vm.example.net")
      kept.update_columns(state: "rejected")
      settings(dialog: "rename")
      post rename_instance_path(web), params: form_of(name: "shop-1", dns_label: "store")
      expect(ChangeRequest.where(kind: "rename").last.dns_to).to eq("store.example.net")
    end
  end

  describe "a merged rename that stopped before it changed anything" do
    it "says so on its card and on its page" do
      change = stands!(rename_change!(web), "failed", steps: { "final_checks" => "failed" }, failure: "shop's plan would update x", **merged, touched_at: nil)
      settings
      expect(text("#rename_state .msg")).to eq("The rename didn't start. web-1 is unchanged. Details")
      expect(page.at_css("#rename_retry")["action"]).to eq(plan_again_change_request_path(change))
      show(change)
      expect(text("#change_notice .now")).to eq("Nothing was touched.")
    end

    it "says that part of it is done when the rest waits for approval" do
      change = stands!(rename_change!(web), "applying", **merged)
      change.update_columns(state: "waiting_for_approval", rename_step: "renamed")
      renamed!
      settings
      expect(text("#rename_state")).to eq("Part of the rename is done. The rest is ready for your approval Review")
    end
  end

  # Whatever failed before a rename still needs its owner after it (owner, 2026-12-22), and is tried again under the new name.
  describe "what failed before it" do
    let(:bell) { ->(css = "details.bell") { get(root_path) && text(css) } }

    def rename!(from: web, to: "shop-1")
      done = stands!(rename_change!(from.reload, name: to), "applied", rename_step: "done", **merged)
      done.update_columns(rename_facts: done.rename_facts.merge("renamed_at" => Time.current.iso8601(6)))
      from.update!(name: to, address: "module.#{to}", dns_name: "#{to}-vm.example.net", file_values: rename_values(to))
      done
    end

    it "keeps an earlier change's failed follow-up in the bell, and its Try again goes to the instance as it is now" do
      added = ChangeRequest.create!(root: "shop", title: "Add volume data (10 GB) to web-1 in shop", kind: "volume_add", files: [ { "write" => rename_values } ], created_at: 1.hour.ago, **ChangeRequest.requested_by(operator))
      stands!(added, "applied", steps: { "final_checks" => "done" }, **merged)
      volumes = run!(added, "volumes", state: "failed")
      volumes.update_columns(parameters: { "tenant" => "shop", "instance" => "web-1" })
      ChangeStep.create!(change_request: added, apply_run: added.apply_run, run: volumes, name: "set_up_volume", state: "follows", created_at: 6.minutes.ago)
      rename!
      rename!(to: "store-1")
      show(added)
      expect([ text("#change_status"), text("#change_notice .now") ]).to eq([ "Needs attention", "It's attached to store-1, but may not be mounted." ])
      expect(page.at_css("#follow_up form")["action"]).to eq(mount_volumes_path(web))
      expect(bell.call).to include("Add volume data to web-1")
      get run_path(volumes)
      expect(page.at_css("#retry_volumes, form[action='#{mount_volumes_path(web)}']")).to be_present

      # Another instance has the old name: a run of it settles nothing here, one of store-1 does.
      travel 1.minute
      done = { job_type: "volumes", state: "succeeded", root: "shop", started_at: Time.current, finished_at: Time.current, **Run.starter_columns(operator) }
      Run.create!(parameters: { "tenant" => "shop", "instance" => "web-1" }, **done)
      show(added)
      expect(text("#change_status")).to eq("Needs attention")
      Run.create!(parameters: { "tenant" => "shop", "instance" => "store-1" }, **done)
      show(added)
      expect(text("#change_status")).to eq("Done")
    end

    it "keeps a failed run in the bell until it is run again under the new name, or the instance is gone" do
      failed = Run.create!(job_type: "backup_now", state: "failed", failure_reason: "error", root: "shop", parameters: { "tenant" => "shop", "instance" => "web-1" }, created_at: 1.hour.ago, finished_at: 1.hour.ago, **Run.starter_columns(operator))
      listed = -> { get(root_path) && page.css("a[href='#{run_path(failed)}']").any? }
      expect(listed.call).to be(true)
      rename!
      expect(listed.call).to be(true)
      travel 1.minute
      other = Run.create!(job_type: "backup_now", state: "succeeded", root: "shop", parameters: { "tenant" => "shop", "instance" => "web-1" }, finished_at: Time.current, **Run.starter_columns(operator)) # another's, of the old name
      expect(listed.call).to be(true)
      other.update_columns(parameters: { "tenant" => "shop", "instance" => "shop-1" })
      expect(listed.call).to be(false)
      other.destroy!
      web.update!(removed_at: Time.current)
      expect(listed.call).to be(false)
    end

    it "keeps a failed rebuild's volumes to try again, and a services change since still settles its install" do
      rebuild = ChangeRequest.new(root: "shop", title: "Rebuild web-1", kind: "rebuild", files: [ { "write" => rename_values } ], target_path: "tf-config/tenants/shop/instance_web-1.tf", created_at: 1.hour.ago, **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) }
      stands!(rebuild, "applied", steps: { "final_checks" => "done" }, services_plan_hash: "x", **merged)
      volumes = run!(rebuild, "volumes", state: "failed")
      volumes.update_columns(parameters: { "tenant" => "shop", "instance" => "web-1", "change_request" => rebuild.id })
      ChangeStep.create!(change_request: rebuild, apply_run: rebuild.apply_run, run: volumes, name: "check_volumes", state: "follows", created_at: 6.minutes.ago)
      rename!
      expect(RebuildRequest.retry_change(web.reload, rebuild.id)).to eq(rebuild)
      expect(RebuildRequest.started_since?(web, rebuild)).to be(false)
      show(rebuild)
      expect(page.at_css("#follow_up form")["action"]).to eq(rebuild_volumes_instance_path(web))
      expect { Runs.mount_volumes!(tenant: "shop", name: "shop-1", actor: operator, change: rebuild) }.not_to raise_error

      install = run!(rebuild, "service_install", state: "failed")
      ChangeStep.where(change_request: rebuild, name: "check_volumes").update_all(name: "install_services", run_id: install.id)
      show(rebuild)
      expect(text("#change_status")).to eq("Needs attention")
      services = ChangeRequest.new(root: "shop", title: "x", kind: "services", state: "applied", target_path: "tf-config/tenants/shop/instance_shop-1.services.yml", files: [], **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) }
      services.update_columns(apply_run_id: run!(services).id)
      show(rebuild)
      expect(text("#change_status")).to eq("Done")
    end

    it "is found by the lists' filters, from an old link too, and isn't another's that has the name since" do
      early = Run.create!(job_type: "backup_now", state: "failed", failure_reason: "error", root: "shop", parameters: { "tenant" => "shop", "instance" => "web-1" }, created_at: 1.hour.ago, finished_at: 1.hour.ago, **Run.starter_columns(operator))
      resize = ChangeRequest.create!(root: "shop", title: "Resize web-1", kind: "resize", state: "rejected", files: [ { "write" => rename_values } ], **ChangeRequest.requested_by(operator))
      renamed = rename!
      hrefs = ->(path) { get(path) && page.css("a.hit").pluck("href") }
      %w[shop/shop-1 shop/web-1].each do |link|
        expect(hrefs.(activity_path(instance: link))).to eq([ renamed, resize ].map { change_request_path(_1) })
        expect(hrefs.(other_activity_path(instance: link))).to eq([ run_path(early) ])
      end
      travel 1.minute
      rename_instance!
      asked = ChangeRequest.create!(root: "shop", title: "Request web-1", state: "rejected", files: [ { "write" => rename_values } ], **ChangeRequest.requested_by(operator))
      own = Run.create!(job_type: "backup_now", state: "succeeded", root: "shop", parameters: { "tenant" => "shop", "instance" => "web-1" }, finished_at: Time.current, **Run.starter_columns(operator))
      expect(hrefs.(activity_path(instance: "shop/web-1"))).to eq([ change_request_path(asked) ])
      expect(hrefs.(other_activity_path(instance: "shop/web-1"))).to eq([ run_path(own) ])
      expect(hrefs.(other_activity_path(instance: "shop/shop-1"))).to eq([ run_path(early) ])
    end
  end
end
