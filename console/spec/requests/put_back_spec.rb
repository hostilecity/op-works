require "rails_helper"

# Put it back (APPLY-MAIN, FR-1.2; mockups put-back.html, put-back-change.html, put-back-refused.html): the button on an instance and
# on its tenant, why it isn't there, the change it opens, and a stopped change that waits for it.
#
# PUT_BACK_DUMPS=<folder> saves each page as it renders, for the pull request's screenshots.
RSpec.describe "Put it back", :signed_in, type: :request do
  let(:vm) { "module.db-1.vsphere_virtual_machine.this" }
  let(:memory) { { "kind" => "outside", "resource" => vm, "setting" => "Memory", "from" => "8 GB", "to" => "16 GB" } }
  let(:cpus) { { "kind" => "outside", "resource" => vm, "setting" => "vCPU", "from" => "4", "to" => "6" } }
  let!(:shop) { overview_tenant!("shop") }
  let!(:db) { overview_vm!("db-1", "shop", drift: [ memory, cpus ]) }

  before { Heartbeat.beat!("worker") }

  def page = Nokogiri::HTML(response.body)

  def text(css) = page.at_css(css)&.text&.squish

  def dump(name) = ENV["PUT_BACK_DUMPS"] && File.write(File.join(ENV["PUT_BACK_DUMPS"], "#{name}.html"), response.body)

  def show(path)
    get path
    expect(response).to have_http_status(:ok)
    page
  end

  def change!(kind, name = "db-1", **attributes)
    values = { "name" => name, "num_cpus" => 4, "memory_mb" => 8192, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0" }
    ChangeRequest.create!(root: "shop", kind:, title: "#{kind.humanize} #{name}", files: [ { "write" => values } ], **ChangeRequest.requested_by(operator), **attributes)
  end

  describe "an instance changed outside the console" do
    it "says what differs and what it should be, and its button opens a change of the whole tenant, once" do
      show(instance_path(db))
      dump("instance")
      expect(text("[aria-labelledby=drift_heading]")).to include("Changed outside the console: 2 differences")
      expect(page.css("[aria-labelledby=drift_heading] tr").map { |row| row.css("th, td").map { _1.text.squish } }).to eq([ [ "Setting", "Should be", "Is now" ], [ "Memory", "8 GB", "16 GB" ], [ "vCPU", "4", "6" ] ])
      expect(page.at_css("#put_back")).to be_present
      expect { post put_back_instance_path(db) }.to change(ChangeRequest, :count).by(1).and change(Run.where(job_type: "propose"), :count).by(1)
      change = ChangeRequest.last
      expect(response).to redirect_to(change_request_path(change))
      expect(flash[:notice]).to eq("Putting db-1 back. It needs your approval once it is ready.")
      expect(change).to have_attributes(kind: "put_back", root: "shop", title: "Put db-1 back as it should be", state: "proposing", target_path: "put_back/shop", files: [ { "put_back" => { "name" => "db-1" } } ])

      show(instance_path(db))
      expect(page.at_css("#put_back")).to be_nil
      expect(text("#put_back_stop")).to eq("It is being put back. Review it")
      expect(page.at_css("#put_back_stop a")["href"]).to eq(change_request_path(change))
      expect { post put_back_instance_path(db) }.not_to change(ChangeRequest, :count)
      expect(flash[:alert]).to eq("Nothing was done. It is being put back.")
      get activity_path(type: "instances", instance: "shop/db-1")
      expect(page.css(".list").text).to include("db-1 back as it should be")
    end

    it "isn't offered for what isn't a difference that main puts right" do
      db.update!(drift: [ memory.merge("stays" => true) ])
      show(instance_path(db))
      expect(page.at_css("#put_back, #put_back_stop")).to be_nil
      expect(text("[aria-labelledby=drift_heading]")).to include("The console doesn't set this, so there is nothing to put back.")
      db.update!(drift: [ { "kind" => "unapplied", "resource" => vm, "setting" => "Whole resource", "change" => "Would be replaced" } ])
      show(instance_path(db))
      expect(page.at_css("#put_back, #put_back_stop")).to be_nil
      db.update!(drift: [ memory ], in_git: false)
      show(instance_path(db))
      expect(page.at_css("#put_back, #put_back_stop")).to be_nil
      db.update!(drift: [], in_git: true)
      show(tenant_path("shop"))
      expect(page.at_css("#drift_heading")).to be_nil
      expect { post put_back_instance_path(db) }.not_to change(ChangeRequest, :count)
      expect(flash[:alert]).to eq("Nothing was done. Nothing differs in shop now.")
    end

    it "leaves a merged change that was never applied to its own page (owner, 2026-12-26)" do
      merged = change!("resize", state: "failed", merge_sha: "c" * 40, merged_at: 1.hour.ago)
      db.update!(drift: [ cpus.merge("kind" => "unapplied", "from" => "2", "to" => "4") ])
      show(instance_path(db))
      expect(text("#put_back_stop")).to eq("Change ##{merged.id} (Resize db-1) is merged and isn't applied: finish it first. Review it")
      expect { post put_back_tenant_path("shop") }.not_to change(ChangeRequest, :count)
      merged.update!(state: "applied")
      show(instance_path(db)) # an edit of main by hand, which no page finishes
      expect(text("[aria-labelledby=drift_heading]")).to include("Not as it should be: 1 difference", "Not applied yet")
      expect(page.at_css("#put_back")).to be_present
    end

    it "is offered for one that is off, which is stopped again after it, and not for one that is suspended" do
      db.update!(power_state: "off")
      show(instance_path(db))
      expect([ page.at_css("#put_back").present?, page.at_css("#put_back_stop") ]).to eq([ true, nil ])
      expect { post put_back_instance_path(db) }.to change(ChangeRequest, :count).by(1)
      ChangeRequest.last.update_columns(state: "rejected")

      db.update!(power_state: "suspended")
      show(instance_path(db))
      expect(text("#put_back_stop")).to eq("db-1 is suspended, and this would turn it on: power it on in ESXi first.")
      expect { post put_back_instance_path(db) }.not_to change(ChangeRequest, :count)
      db.update!(drift: [ { "kind" => "outside", "resource" => "module.db-1.cloudflare_record.this[0]", "setting" => "DNS address", "from" => "10.28.192.6", "to" => "10.28.192.9" } ])
      show(instance_path(db)) # its DNS record isn't it
      expect(page.at_css("#put_back")).to be_present
    end

    it "waits for a rename or a move that holds the tenant" do
      other = change!("resize", "web-1", state: "applied")
      RootHold.take!(other, [ "shop" ])
      show(instance_path(db))
      expect(text("#put_back_stop")).to start_with("Tenant shop is held by move ##{other.id}")
      expect { post put_back_instance_path(db) }.not_to change(ChangeRequest, :count)
    end
  end

  describe "a tenant that differs" do
    it "has the same card and button, with every instance's differences and the rest of its root's" do
      overview_vm!("web-1", "shop", drift: [ cpus.merge("resource" => "module.web-1.vsphere_virtual_machine.this") ])
      shop.update!(drift: [ { "kind" => "outside", "resource" => "vsphere_virtual_disk.old_logs", "setting" => "Other settings", "names" => [ "size" ] } ])
      show(tenant_path("shop"))
      dump("tenant")
      expect(text("[aria-labelledby=drift_heading]")).to include("Changed outside the console: 4 differences")
      expect(page.css("[aria-labelledby=drift_heading] tr").map { |row| row.css("th, td").map { _1.text.squish } })
        .to eq([ [ "Instance", "Setting", "Should be", "Is now" ], [ "db-1", "Memory", "8 GB", "16 GB" ], [ "db-1", "vCPU", "4", "6" ], [ "web-1", "vCPU", "4", "6" ], [ "—", "Other settingsvsphere_virtual_disk.old_logs", "size" ] ])
      post put_back_tenant_path("shop")
      expect(ChangeRequest.last).to have_attributes(title: "Put shop back as it should be", files: [ { "put_back" => { "name" => nil } } ], instance_name: "")
      expect(response).to redirect_to(change_request_path(ChangeRequest.last))
    end

    it "is a legacy tenant too, by its own address" do
      Tenant.find_by!(key: "legacy/fleet").update!(drift: [ { "kind" => "outside", "resource" => "vsphere_virtual_disk.old_logs", "setting" => "Other settings", "names" => [ "size" ] } ])
      show(legacy_tenant_path("fleet"))
      expect(page.at_css("form[action='/tenants/legacy/fleet/put-back']")).to be_present
      post put_back_legacy_tenant_path("fleet")
      expect(ChangeRequest.last).to have_attributes(root: "legacy/fleet", title: "Put fleet back as it should be", target_path: "put_back/legacy/fleet")
      post "/tenants/nobody/put-back"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "its change's page" do
    let(:totp_secret) { enrol_second_factor(operator).first }
    let(:change) { ChangeRequest.propose!(root: "shop", kind: "put_back", title: "Put db-1 back as it should be", files: [ { "put_back" => { "name" => "db-1" } } ], actor: operator) }

    def waits!
      was, now = old_vm("db-1", cpus: 4, memory: 8192), old_vm("db-1", cpus: 6, memory: 16_384)
      plan = plan_of(planned(vm, "update", before: now, after: was), resource_drift: [ planned(vm, "update", before: was, after: now) ])
      run = Run.find_by!(job_type: "propose")
      run.update!(state: "succeeded", summary: plan.summary)
      change.waiting_on!(plan_run: run, plan:, head_sha: "a" * 40, base_sha: nil, summary: Runs::ChangeSummary.for(change, plan))
    end

    it "is as drawn: what each setting is and becomes, the restart to confirm, and no pull request; approved with a code" do
      totp_secret
      change
      waits!
      show(change_request_path(change))
      dump("change")
      expect(text("h1")).to eq("Put db-1 back as it should be")
      expect(page.css(".chg-diff").map { _1.text.squish }).to eq([ "db-1's vCPU 6 → becomes 4", "db-1's memory 16 GB → becomes 8 GB" ])
      expect(page.css(".chg-effects li").map { _1.text.squish }).to eq([ "db-1 restarts", "Nothing else changes" ])
      expect(page.at_css("#approve_change input[name=power_off]")["required"]).to be_present
      expect(text("#no_files")).to eq("None: main as it is. There's nothing to merge.")
      expect(text("#technical_details")).to include("aaaaaaa on main")
      expect(text("#technical_details")).not_to include("ull request")
      post approve_change_request_path(change), params: { plan_hash: change.plan_hash, second_factor_code: totp_code(totp_secret) }
      expect(change.reload.state).to eq("waiting_for_approval") # its restart wasn't confirmed
      post approve_change_request_path(change), params: { plan_hash: change.plan_hash, power_off: "1", second_factor_code: totp_code(totp_secret) }
      expect(change.reload.state).to eq("applying")
      expect(flash[:notice]).to eq("Approved. Putting db-1 back as it should be.")
      show(change_request_path(change))
      expect(text("h1")).to eq("Putting db-1 back as it should be")
      expect(page.text).to include("Final checks", "Put it back")
    end

    it "can't be approved while a merged change waits to be applied" do
      change
      waits!
      other = change!("resize", "web-1", state: "failed", merge_sha: "c" * 40, merged_at: 1.minute.ago)
      show(change_request_path(change))
      expect(text("#change_notice")).to include("Change ##{other.id} (Resize web-1) is merged and isn't applied: finish it first.")
      post approve_change_request_path(change), params: { plan_hash: change.plan_hash, power_off: "1", second_factor_code: totp_code(totp_secret) }
      expect(change.reload.state).to eq("waiting_for_approval")
      expect(flash[:alert]).to start_with("Nothing was approved: Change ##{other.id}")
    end

    it "says why it ended, or that it stopped partway, with Try again and Reject" do
      change.failed!(from: "proposing", message: "there is nothing to put back: shop is as it should be", final: true)
      show(change_request_path(change))
      expect([ text("h1"), text("#change_status"), text("#change_notice .now"), text("#change_notice .why") ])
        .to eq([ "Put db-1 back as it should be can't go ahead", "Not done", "Nothing was done.", "There is nothing to put back: shop is as it should be" ])
      expect(page.css("#change_notice button")).to be_empty

      change.update_columns(touched_at: Time.current, approved_at: Time.current)
      show(change_request_path(change))
      expect([ text("#change_status"), text("#change_notice .now") ]).to eq([ "Needs attention", "It failed partway, so shop may be partly changed." ])
      expect(page.css("#change_notice button").map(&:text)).to eq([ "Try again", "Reject" ])
      expect(text(".bell-badge")).to eq("2") # it, and db-1
      post reject_change_request_path(change)
      expect(change.reload.state).to eq("rejected")
    end
  end

  describe "several tenants under one approval" do
    let(:change) { PutBackSeveralRequest.new(tenants: %w[lab payments shop].map { Tenant.find_by!(key: _1) }).submit!(actor: operator) }

    before { %w[lab payments].each { overview_tenant!(_1) } }

    def dns(name) = planned("module.#{name}.cloudflare_record.this[0]", "update", before: record(name, ttl: 3600), after: record(name))

    def waits!(left_out: {}, **plans)
      change.put_back_found!(left_out:, as_is: [])
      plan = plans.one? ? plans.values.first : Runs::CombinedPlan.new(plans.transform_keys(&:to_s))
      run = Run.find_by!(job_type: "propose")
      run.update!(state: "succeeded", summary: plan.summary)
      change.waiting_on!(plan_run: run, plan:, head_sha: "a" * 40, base_sha: nil, summary: Runs::ChangeSummary.for(change, plan))
    end

    it "lists the DNS records by tenant, and nothing else when there is nothing" do
      waits!(lab: plan_of(dns("lab-1"), dns("lab-2")), payments: plan_of(dns("queue-1")), shop: plan_of(dns("db-1")))
      show(change_request_path(change))
      dump("several")
      expect(text("h1")).to eq("Put 3 tenants back as they should be")
      expect(text(".chg-times h2")).to eq("DNS records remembered for 1 hour → becomes 5 minutes")
      expect(page.css(".chg-times .chg-rows > div").map { |row| [ row.at_css("dt").text, *row.css("dd span").map(&:text) ] }).to eq([ %w[lab lab-1.example.net lab-2.example.net], %w[payments queue-1.example.net], %w[shop db-1.example.net] ])
      expect(page.at_css("#other_differences, #left_out")).to be_nil
      expect(page.css(".chg-effects li").map { _1.text.squish }).to eq([ "Nothing else changes" ])
      show(activity_path(tenant: "payments"))
      expect(page.css(".list").text.squish).to include("Put 3 tenants back as they should be", "3 tenants")
      show(tenant_path("payments", tab: "activity"))
      expect(page.text).to include("Put 3 tenants back as they should be")
    end

    it "sets every other difference apart, first, and names who is left out" do
      was, now = old_vm("db-1", cpus: 6), old_vm("db-1", cpus: 4)
      disk = planned("vsphere_virtual_disk.old_logs", "update", before: volume_file("volumes/old/logs.vmdk", 10), after: volume_file("volumes/old/logs.vmdk", 20))
      waits!(left_out: { "payments" => "The console can't reach registry.terraform.io." }, lab: plan_of(dns("lab-1"), disk), shop: plan_of(dns("db-1"), planned(vm, "update", before: was, after: now)))
      show(change_request_path(change))
      dump("several-more")
      expect(text("h1")).to eq("Put 2 tenants back as they should be")
      expect(page.css(".chg-story > *").first(3).map { _1["id"] || _1["class"] }).to eq([ "other_differences", "left_out", "chg-times" ])
      expect(text("#other_differences h2")).to eq("2 other differences")
      expect(page.css("#other_differences h3").map(&:text)).to match_array(%w[lab shop])
      expect(page.css("#other_differences li").map { _1.text.squish }).to match_array([ "db-1's vCPU: 6 → becomes 4", "vsphere_virtual_disk.old_logsupdated in place: size 10 → 20" ])
      expect(text("#left_out")).to eq("Left out payments: The console can't reach registry.terraform.io.")
      expect(page.css(".chg-times dt").map(&:text)).to eq(%w[lab shop])
      expect(page.css(".chg-effects li").map { _1.text.squish }).to include("db-1 restarts")
      expect(page.text).not_to include("Nothing else changes")
    end

    it "says whose changes may be half done when nothing says where it stopped" do
      waits!(lab: plan_of(dns("lab-1")), shop: plan_of(dns("db-1")))
      change.update_columns(state: "failed", failure: "the worker stopped", approved_at: Time.current, touched_at: Time.current)
      show(change_request_path(change))
      expect(text("h1")).to eq("Couldn't put 3 tenants back as they should be")
      expect(text("#change_notice .now")).to eq("It failed partway, so some of its tenants may be partly changed.")
    end
  end

  # put-back-refused.html
  describe "a change that stopped because more than it asks for would change" do
    let(:grow) do
      change!("resize", "web-1", state: "failed", pr_number: 7, replan_head_sha: "b" * 40, put_back_root: "shop", failure: "the plan would update #{vm}: put shop back as it should be first, then try again; nothing was changed")
    end

    def buttons = page.css("#change_notice .chg-line a, #change_notice .chg-line button").map { [ _1.text, _1["href"] ].compact }

    it "says which instance was changed, and leads to its button" do
      show(change_request_path(grow))
      dump("refused")
      expect([ text("h1"), text("#change_notice .now"), text("#change_notice .why") ])
        .to eq([ "Couldn't check this change", "Nothing was done: db-1 was changed outside the console.", "Put it back first, then try again." ])
      expect(buttons.first(3)).to eq([ [ "See what changed", instance_path(db, anchor: "drift_heading") ], [ "Try again" ], [ "Reject" ] ])
      expect(page.text).not_to match(/apply main/i)
    end

    it "leads to the tenant when it isn't one instance's, or no plan has found it yet, and says once it was put back" do
      overview_vm!("web-2", "shop", drift: [ cpus ])
      show(change_request_path(grow))
      expect([ text("#change_notice .now"), text("#change_notice .why"), buttons.first.last ])
        .to eq([ "Nothing was done: db-1 and web-2 were changed outside the console.", "Put them back first, then try again.", tenant_path("shop", anchor: "drift_heading") ])

      Instance.update_all(drift: [])
      show(change_request_path(grow))
      expect(text("#change_notice .now")).to eq("Nothing was done: shop isn't as it should be.")
      show(tenant_path("shop"))
      expect(text("[aria-labelledby=drift_heading]")).to include("Resize web-1 waits until shop is put back.")
      expect { post put_back_tenant_path("shop") }.to change(ChangeRequest.where(kind: "put_back"), :count).by(1)

      ChangeRequest.find_by!(kind: "put_back").update!(state: "applied", updated_at: 1.minute.from_now)
      show(change_request_path(grow))
      expect([ text("#change_notice .now"), text("#change_notice .why"), buttons.first ]).to eq([ "Nothing was done, and shop was put back since.", "Try again.", [ "Try again" ] ])
      show(tenant_path("shop"))
      expect(page.at_css("#drift_heading")).to be_nil
    end
  end
end
