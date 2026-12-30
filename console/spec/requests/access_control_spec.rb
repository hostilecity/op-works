require "rails_helper"

# Cloudflare Access (CLOUDFLARE-ACCESS-SERVICE, FR-6.9, ADR 0025; mockups services-v3-cf-access*.html): its marketplace
# card and install, the Access Control tab with each hostname's state, the hostname view, the dialogs that open changes of
# the generated file, and the allow lists, whose addresses stay in the console. Addresses are example.com ones.
RSpec.describe "Cloudflare Access", :signed_in, type: :request do
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let!(:tenant) { new_tenant!("shadetree", posture: "public", state: "ready", interface_identifier: "opt9", root_written: true) }
  let!(:vm) { Instance.create!(tenant: "shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true, power_state: "on", family: "debian13") }
  let!(:staging) { Instance.create!(tenant: "shadetree", name: "stg-shadetree", address: "module.stg-shadetree", in_git: true, in_state: true, power_state: "on", family: "debian13") }
  let(:account) { "0123456789abcdef0123456789abcdef" }
  let(:secret) { enrol_second_factor(operator).first }

  before do
    StoredCatalog.record!(catalog:, commit_sha: "c" * 40)
    InstanceService.create!(tenant: "shadetree", name: "shadetree", state: "generated", services: {}, commit_sha: "a" * 40, synced_at: Time.current)
    Integration.transaction do
      Integration.for("cloudflare").change!(settings: { zones: "example.com" }, secret: "cf-token-#{'c' * 30}", actor: operator)
      Integration.for("state_bucket").change!(settings: { bucket: "tf-state-example", prefixes: "projects/, tenants/" },
                                              secret: { type: "service_account", private_key_id: "0" * 40, private_key: "k", client_email: "state@example.iam.gserviceaccount.com" }.to_json, actor: operator)
    end
  end

  def page = Nokogiri::HTML(response.body)

  def dump(name) = ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)

  def dialog = page.at_css("dialog#service_dialog")

  def alert = page.at_css("dialog#service_dialog [role=alert], #access_refused")&.text&.squish

  def tab_path(**query) = instance_path(vm, tab: AccessControl::SERVICE, **query)

  # The Cloudflare integration's last test, as the worker records it (Integrations::Checks::Cloudflare).
  def checked!(missing: [], out: [], one_time_pin: true, apps: [])
    results = [ { "ok" => true, "text" => "The token is active" }, { "ok" => true, "text" => "Can edit example.com's records", "zone" => { "name" => "example.com", "id" => "a" * 32 } }, { "ok" => true, "text" => "The zones are in account hostilecity", "access_account" => { "id" => account, "name" => "hostilecity" } } ]
    results << if out.include?(:apps) then { "ok" => false, "optional" => true, "text" => "Optional: couldn't list Access applications: HTTP 503: Unavailable: test again" }
    elsif missing.include?(:apps) then { "ok" => false, "optional" => true, "text" => "Optional: can't list Access applications (HTTP 403): give the token Access: Apps and Policies › Edit, for Cloudflare Access" }
    else { "ok" => true, "text" => "Lists Access applications (Access: Apps and Policies › Edit)", "access_apps" => { "domains" => apps.join(",") } }
    end
    results << if out.include?(:idp) then { "ok" => false, "optional" => true, "text" => "Optional: couldn't list identity providers: HTTP 503: Unavailable: test again" }
    elsif missing.include?(:idp) then { "ok" => false, "optional" => true, "text" => "Optional: can't list identity providers (HTTP 403): give the token Access: Identity Providers › Read, for Cloudflare Access" }
    else { "ok" => true, "text" => "Lists identity providers (Access: Identity Providers › Read)", "access_login" => { "onetimepin" => one_time_pin ? "yes" : "no" } }
    end
    run = Run.create!(job_type: "integration_check", parameters: { "integration" => "cloudflare" }, state: "succeeded", finished_at: Time.current, **Run.starter_columns(Audit::SYSTEM))
    Integration.for("cloudflare").update_columns(last_checked_at: Time.current, last_check_state: Integration.passed?(results) ? "passed" : "failed", check_results: results, last_check_run_id: run.id)
  end

  def list!(name, *emails) = AccessAllowList.create!(name:).tap { |list| emails.each { list.members.create!(email: _1) } }

  def host(name, allow: "owner-only", session: "24h", bypass: []) = { "hostname" => name, "allow" => allow, "session" => session, "bypass" => bypass }

  # An access_control change on main: merged, applied.
  def merged!(instance, hostnames, applied: true)
    change = ChangeRequest.propose!(root: instance.tenant, kind: "access_control", title: "Cloudflare Access on #{instance.name}", actor: operator,
                                    files: [ { "access_control" => { "tenant" => instance.tenant, "name" => instance.name, "hostnames" => hostnames } } ])
    change.update!(state: applied ? "applied" : "failed", merge_sha: "d" * 40, merged_at: Time.current) # failed after its merge: still pending
    change
  end

  describe "the marketplace card and Install" do
    it "says Cloudflare Access couldn't be listed when Cloudflare only didn't answer, never that a permission or One-time PIN is missing" do
      [ [ :apps ], [ :idp ], %i[apps idp] ].each do |out|
        checked!(out:)
        get instance_path(vm, tab: "services", install: "cloudflare_access")
        dump("access-install-not-listed")
        expect(dialog.at_css("#access_not_listed").text).to eq("Cloudflare Access couldn’t be listed at the last test. Test Cloudflare again.")
        expect(page.css("li.c-sv").map(&:text).join).to include("again: its access apps couldn't be listed")
        expect(dialog.text).not_to match(/lacks|Missing|no One-time PIN|isn't checked/)
        expect(dialog.css("a").map { _1.text.strip }).to include("Check again")
        expect(dialog.at_css("button[type=submit]")["disabled"]).not_to be_nil
        expect { post install_access_control_instance_path(vm), params: { access_control: { list_name: "owner-only", email: "owner@example.com" } } }.not_to change(ChangeRequest, :count)
        expect(alert).to include("Cloudflare Access couldn't be listed at the last test: test Cloudflare again in Settings, Integrations.")
        expect(Integrations::Cloudflare.access).to have_attributes(ready?: false, missing: [], account: { "id" => account, "name" => "hostilecity" })
      end

      checked!(missing: [ :apps ], out: [ :idp ]) # the refusal is named, and only it
      get instance_path(vm, tab: "services", install: "cloudflare_access")
      expect(dialog.at_css("#access_token_check").text.squish).to include("token lacks Access: Apps and Policies › Edit.")
      expect(dialog.text).not_to include("One-time PIN", "Identity Providers › Read")
    end

    it "offers Install on a new tenant's instance, refusing it until the token is checked, has both permissions and the account has One-time PIN" do
      get instance_path(vm, tab: "services")
      card = page.css("li.c-sv").find { _1.at_css("strong").text == "Cloudflare Access" }
      expect(card.at_css(".stt").text.squish).to eq("Not offered Test Cloudflare first") # and nothing to press that would be refused
      expect(card.text).to include("Security", "a one-time PIN to allowed email addresses")
      expect(card.at_css(".stt a")["href"]).to eq(edit_integration_path("cloudflare"))
      expect(card.at_css("a#install_cloudflare_access")).to be_nil

      get instance_path(vm, tab: "services", install: "cloudflare_access")
      expect(dialog.at_css("#access_token_check").text.squish).to include("isn't checked for Cloudflare Access yet")
      expect(dialog.at_css("button[type=submit]")["disabled"]).to eq("disabled")

      checked!(missing: [ :apps ])
      get instance_path(vm, tab: "services", install: "cloudflare_access")
      dump("access-install-missing")
      expect(dialog.at_css("#access_token_check").text.squish).to include("token lacks Access: Apps and Policies › Edit", "then check again")
      expect(dialog.at_css(".svc-pill").text).to eq("Missing")
      expect(page.css("li.c-sv").map { _1.text.squish }.join).to include("Cloudflare's token needs Access: Apps and Policies › Edit")
      expect(Integrations::Cloudflare.checked?(Integration.for("cloudflare"))).to be(true) # apart: the zones stay offered
      get edit_integration_path("cloudflare")
      expect(Nokogiri::HTML(response.body).at_css("#check_heading").parent.parent.text).to include("give the token Access: Apps and Policies › Edit")
      post install_access_control_instance_path(vm), params: { access_control: { list_name: "owner-only", email: "owner@example.com" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(alert).to include("The Cloudflare integration's token lacks Access: Apps and Policies › Edit")

      checked!(one_time_pin: false)
      get instance_path(vm, tab: "services", install: "cloudflare_access")
      dump("access-install-no-otp")
      expect(dialog.at_css("#access_no_otp").text).to include("no One-time PIN login method", "Zero Trust › Integrations › Identity providers")

      checked!
      get instance_path(vm, tab: "services", install: "cloudflare_access")
      dump("access-install")
      expect(dialog.at_css("#access_token_check").text.squish).to include("token has Access: Apps and Policies › Edit and Access: Identity Providers › Read")
      expect(dialog.at_css("#access_control_list_name")["value"]).to eq("owner-only")
      expect(dialog.at_css("button[type=submit]")["disabled"]).to be_nil
      expect(dialog.text).not_to include("onetimepin")
      expect(page.at_css("a#install_cloudflare_access")["href"]).to eq(instance_path(vm, tab: "services", install: "cloudflare_access"))

      post install_access_control_instance_path(vm), params: { access_control: { list_name: "Owner Only", email: "nope" } }
      expect(alert).to include("Name the first allow list", "Give the first allow list an email address")
      expect(AccessAllowList.count).to eq(0)
    end

    it "opens a change writing the file, and the root's variables.tf for the first in the root, and saves the first list in the console only" do
      checked!
      post install_access_control_instance_path(vm), params: { access_control: { list_name: "owner-only", email: " Owner@Example.com " } }
      change = ChangeRequest.last
      expect(response).to redirect_to(change_request_path(change))
      expect(change).to have_attributes(kind: "access_control", root: "shadetree", title: "Install Cloudflare Access on shadetree", target_path: "tf-config/tenants/shadetree/access_control_shadetree.tf")
      expect(change.files).to eq([ { "access_control" => { "tenant" => "shadetree", "name" => "shadetree", "hostnames" => [] } },
                                   { "tenant_root" => { "tenant" => "shadetree", "file" => "variables.tf", "bucket" => "tf-state-example", "access" => true } } ])
      expect(change.paths).to eq(%w[tf-config/tenants/shadetree/access_control_shadetree.tf tf-config/tenants/shadetree/variables.tf])
      expect(change.file_operations.last.last.body).to include("access_allow_lists")
      expect(change.files.to_json).not_to include("example.com")
      expect(AccessAllowList.find_by!(name: "owner-only").addresses).to eq([ "owner@example.com" ])
      expect(AuditEvent.where(action: "access_list.saved").sole.changeset).to eq("addresses" => [ [], [ "owner@example.com" ] ])

      get instance_path(vm, tab: "services")
      expect(page.css("li.c-sv").find { _1.at_css("strong").text == "Cloudflare Access" }.at_css(".stt").text).to start_with("Installing")
      get instance_path(vm, tab: "services", install: "cloudflare_access")
      expect(dialog).to be_nil # only while it's available

      # A second instance in the root: no variables.tf while the first's change, which writes it, is open; then none needed.
      AccessControlRequest.new(instance: staging, operation: "install").tap do |form|
        expect(form.refusal).to eq("Change ##{change.id} writes shadetree's variables.tf for Cloudflare Access: approve or reject it first.")
      end
      change.update!(state: "applied", merge_sha: "d" * 40, merged_at: Time.current)
      post install_access_control_instance_path(staging)
      second = ChangeRequest.last
      expect(second.files).to eq([ { "access_control" => { "tenant" => "shadetree", "name" => "stg-shadetree", "hostnames" => [] } } ])
      expect(AccessAllowList.count).to eq(1) # lists exist: the dialog asks for none
      get instance_path(staging, tab: "services", install: "cloudflare_access")
      expect(response.body).not_to include("access_control_list_name")
    end

    it "isn't offered in a legacy tenant's root, and asks for the State bucket" do
      old = Instance.create!(tenant: "legacy/fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, power_state: "on")
      get instance_path(old, tab: "services")
      card = page.css("li.c-sv").find { _1.at_css("strong").text == "Cloudflare Access" }
      expect(card.at_css(".stt").text).to start_with("Not offered")
      expect(card.text).to include("It needs a new tenant: move fleet into one first")

      checked!
      Integration.for("state_bucket").update_columns(settings: {})
      expect(AccessControlRequest.new(instance: vm, operation: "install").refusal).to eq("Set up the State bucket in Settings, Integrations first.")
    end
  end

  describe "the Access Control tab" do
    before do
      checked!(apps: [ "status.example.com" ])
      list!("owner-only", "owner@example.com")
    end

    it "shows each hostname protected, drifted or pending, the lists, Cloudflare and About" do
      merged!(vm, [])
      get tab_path
      expect(page.css("nav.tabs a").map { _1.text.squish }).to eq([ "Overview", "Services", "Access Control", "Disks", "Settings" ])
      expect(page.at_css("#access_hosts").text).to include("No hostname is protected yet")
      expect(page.at_css("#remove_access_control")["href"]).to eq(tab_path(dialog: "remove"))

      merged!(vm, [ host("shadetree.example.com", bypass: [ "/up", "/webhooks/*" ]), host("app.shadetree.example.com", session: "30m") ])
      plan = Run.create!(job_type: "plan", parameters: { "root" => "shadetree" }, root: "shadetree", state: "succeeded", **Run.starter_columns(Audit::SYSTEM))
      vm.update!(last_plan_run: plan, observed_at: Time.current, drift: [
        { "kind" => "outside", "resource" => %(module.access_control_shadetree.cloudflare_zero_trust_access_application.host["app.shadetree.example.com"]), "setting" => "Other settings", "names" => %w[session_duration] },
        { "kind" => "outside", "resource" => %(module.access_control_shadetree.cloudflare_zero_trust_access_application.bypass["app.shadetree.example.com/up"]), "setting" => "Whole resource", "change" => "Deleted outside Terraform" }
      ])
      pending = AccessControlRequest.new(instance: vm, operation: "protect", hostname: "admin.shadetree.example.com", allow: "owner-only", session: "24h").submit!(actor: operator)
      get tab_path
      dump("access-tab")
      rows = page.css("#access_hosts li.tn").map { |row| [ row.at_css(".who").text.squish, row.at_css(".stt").text.squish, row.at_css("a.hit")["href"] ] }
      expect(rows).to eq([ [ "shadetree.example.com owner-only · 24 hours · 2 bypass paths", "Protected", tab_path(hostname: "shadetree.example.com") ],
                           [ "app.shadetree.example.com owner-only · 30 minutes · 0 bypass paths", "Changed outside the console 2 differences · Configuration", tab_path(hostname: "app.shadetree.example.com") ],
                           [ "admin.shadetree.example.com", "Pending Change ##{pending.id}, being checked", change_request_path(pending) ] ])
      expect(page.css("#access_tiles > div").map { |tile| [ tile.at_css("dt").text, tile.at_css("dd").xpath("node()[not(self::small)]").text, tile.at_css("dd > small")&.text.to_s ].map(&:squish) }).to eq([
        [ "Protected", "2", "1 pending" ], [ "Configuration", "Changed outside the console", "" ],
        [ "Allow lists", "1", "owner-only, 1 address" ], [ "Login method", "One-time PIN", "A code by email" ]
      ])
      expect(page.at_css("#access_lists").text.squish).to include("owner-only 1 address · used by 2 hostnames")
      expect(page.at_css("#access_runs").text.squish).to include("Changed outside the console: 2 differences", "Propose ##{Run.where(job_type: 'propose').last.id}: Protect admin.shadetree.example.com")
      expect(page.text).to include("hostilecity", "access_control_shadetree.tf in tenant shadetree's root")
      expect(page.at_css("#access_about").text).to include("Change ##{pending.id}, being checked: wait for it first.")
      expect(response.body).not_to include("owner@example.com")

      get tab_path(hostname: "shadetree.example.com")
      dump("access-host")
      order = page.css("#access_order li").map { |row| row.css(".n, strong, small, .stt").map { _1.text.squish } }
      expect(order).to eq([ [ "1", "/webhooks/*", "Everyone", "Bypass" ], [ "2", "/up", "Everyone", "Bypass" ],
                            [ "3", "Everything else", "owner-only, by One-time PIN", "Allow" ], [ "4", "Everything else", "Anyone else", "Block" ] ])
      expect(page.at_css("#access_signin").text.squish).to include("owner-only · 1 address", "24 hours, then sign in again")
      expect(page.text).to include("2, one per path", "op-works: owner-only (reusable)", "Open in Cloudflare")
      expect(page.at_css("a[href^='https://one.dash.cloudflare.com/#{account}']")).to be_present
      get tab_path(hostname: "app.shadetree.example.com")
      expect(page.text).to include("Changed outside the console", "None")
      # What is on main and not applied yet was changed by nobody.
      vm.update!(drift: vm.drift.map { _1.merge("kind" => "unapplied") })
      get tab_path
      expect(page.at_css("#access_hosts").text.squish).to include("Not as it should be 2 differences")
      expect([ page.at_css("#access_tiles").text, page.at_css("#access_runs").text.squish ]).to match([ include("Not as it should be"), include("Not as it should be: 2 differences") ])
      expect(page.text).not_to include("Changed outside the console")
      get tab_path(hostname: "app.shadetree.example.com")
      expect(page.text).to include("Not as it should be").and(satisfy { !_1.include?("Changed outside the console") })
      get tab_path(hostname: "nowhere.example.com")
      expect(page.at_css("#access_hosts")).to be_present # back to the list

      # The Configuration card shows the Access drift like any other.
      get instance_path(vm, tab: "overview")
      expect(page.text).to include("cloudflare_zero_trust_access_application.host")
    end

    it "protects a hostname, refusing one made outside op-works, one another instance has, a bad name and an empty list" do
      merged!(vm, [])
      merged!(staging, [ host("stg.example.com") ])
      list!("empty")
      get tab_path(dialog: "protect")
      dump("access-protect")
      expect(dialog.at_css("#service_dialog_title").text).to eq("Protect a hostname on shadetree")
      expect(dialog.css("#access_allow option").map(&:text)).to eq([ "owner-only · 1 address" ])
      expect(dialog.css("#access_session option").map(&:text)).to eq([ "24 hours", "30 minutes", "6 hours", "7 days", "30 days" ])

      post protect_access_control_instance_path(vm), params: { access_control: { hostname: "status.example.com", allow: "owner-only", session: "24h" } }
      dump("access-protect-exists")
      expect(response).to have_http_status(:unprocessable_content)
      expect(alert).to include("Cloudflare already has an Access application for this hostname, made outside op-works. Remove it in Cloudflare first")
      expect(dialog.at_css("#access_hostname")["value"]).to eq("status.example.com")
      checked!(apps: [ "docs.example.com/admin" ]) # a path of it, which that application would keep
      post protect_access_control_instance_path(vm), params: { access_control: { hostname: "docs.example.com", allow: "owner-only", session: "24h" } }
      expect(alert).to include("Cloudflare already has an Access application for docs.example.com/admin, made outside op-works.")
      checked!(apps: [ "status.example.com" ])
      {
        { hostname: "stg.example.com" } => "stg.example.com is protected on stg-shadetree already.",
        { hostname: "not a host" } => "Type a hostname",
        { hostname: "new.example.com", allow: "empty" } => "Pick an allow list with an address",
        { hostname: "new.example.com", session: "7d" } => "Pick a session"
      }.each do |typed, words|
        post protect_access_control_instance_path(vm), params: { access_control: { allow: "owner-only", session: "24h" }.merge(typed) }
        expect(alert).to include(words)
      end

      post protect_access_control_instance_path(vm), params: { access_control: { hostname: "Shadetree.Example.com.", allow: "owner-only", session: "168h" } }
      change = ChangeRequest.last
      expect(response).to redirect_to(change_request_path(change))
      expect(change).to have_attributes(title: "Protect shadetree.example.com on shadetree")
      expect(change.files.first.dig("access_control", "hostnames")).to eq([ host("shadetree.example.com", session: "168h") ])
      post protect_access_control_instance_path(vm), params: { access_control: { hostname: "x.example.com", allow: "owner-only", session: "24h" } }
      expect(alert).to include("Change ##{change.id} on shadetree's Cloudflare Access is open: approve or reject it first.")
      change.update!(state: "applied", merge_sha: "e" * 40, merged_at: Time.current)
      post protect_access_control_instance_path(vm), params: { access_control: { hostname: "shadetree.example.com", allow: "owner-only", session: "24h" } }
      expect(alert).to include("shadetree.example.com is protected on shadetree already.")
    end

    it "refuses a hostname outside the zones that the token can edit, and says when they can't be told" do
      merged!(vm, [])
      protect = lambda do |hostname|
        post protect_access_control_instance_path(vm), params: { access_control: { hostname:, allow: "owner-only", session: "24h" } }
        alert
      end
      expect(protect.("shop.exmaple.com")).to include("shop.exmaple.com isn't in a zone the Cloudflare token can edit: example.com.")
      expect(protect.("notexample.com")).to include("isn't in a zone")
      Integration.for("cloudflare").update_columns(last_check_state: "failed")
      expect(protect.("shop.example.com")).to include("Whether shop.example.com is in one of your zones can't be told. Cloudflare's last connection test failed: fix it in Settings, Integrations, and test again.")
      expect(ChangeRequest.pending).to be_empty
      checked!
      expect(protect.("example.com")).to be_nil # the zone itself is one of its hostnames
      expect(ChangeRequest.pending.sole.title).to eq("Protect example.com on shadetree")
    end

    # Cloudflare never accepts it: main has it, and it can neither be finished nor rejected.
    describe "a change on main that stopped" do
      let!(:stopped) do
        merged!(vm, [ host("app.example.com") ])
        merged!(vm, [ host("app.example.com"), host("odd.example.com") ], applied: false)
      end

      def ask(operation, **values) = AccessControlRequest.new(instance: vm, operation:, allow: "owner-only", session: "24h", **values)

      def unprotect = ask("unprotect", hostname: "odd.example.com").submit!(actor: operator)

      def states(*changes) = changes.map { _1.reload.state }

      it "gives way to another of the instance, and says so on its own page, on the tab and on the hostname's view" do
        get change_request_path(stopped)
        expect(page.at_css("#access_way_out").text).to eq("Or change it on shadetree's Access Control tab.")
        expect(page.css("form[action$='/reject']")).to be_empty
        stopped.update!(state: "waiting_for_approval")
        expect(stopped.reject!(actor: operator)).to be(false)
        get change_request_path(stopped)
        expect(page.at_css("#access_way_out a")["href"]).to eq(tab_path)
        stopped.update!(state: "failed")
        get tab_path
        rows = page.css("#access_hosts li.tn").map { |row| [ row.at_css(".who strong").text, row.at_css(".stt").text.squish, row.at_css("a.hit")["href"] ] }
        expect(rows).to eq([ [ "app.example.com", "Protected", tab_path(hostname: "app.example.com") ], [ "odd.example.com", "Not in place Change ##{stopped.id} didn't finish", tab_path(hostname: "odd.example.com") ] ])
        expect(page.at_css("#access_tiles dd").text.squish).to eq("1")

        change = unprotect
        expect(change.files.first.dig("access_control", "hostnames").pluck("hostname")).to eq([ "app.example.com" ])
        expect(stopped.reload).to have_attributes(state: "superseded", superseded_by: change)
        get change_request_path(stopped)
        expect(page.at_css("#change_replaced").text).to include("takes its place once it is applied")
        change.update!(state: "applied", merge_sha: "e" * 40, merged_at: Time.current)
        expect(AccessControl.new(vm).hosts.map(&:hostname)).to eq([ "app.example.com" ])
        get change_request_path(stopped)
        expect(page.at_css("#change_replaced").text).to include("took its place")
      end

      it "gives way to every other change that the tab offers, but not to one that puts the app online" do
        { "protect" => { hostname: "new.example.com" }, "edit" => { hostname: "app.example.com", session: "6h" }, "add_bypass" => { hostname: "app.example.com", path: "/up" }, "unprotect" => { hostname: "app.example.com" } }.each do |operation, values|
          change = ask(operation, **values).submit!(actor: operator)
          expect(states(stopped, change)).to eq(%w[superseded proposing]), operation
          expect(change.reload.stopped_access).to be_nil
          change.update!(state: "waiting_for_approval")
          expect(change.reject!(actor: operator)).to be(true)
          expect(states(stopped, change)).to eq(%w[failed rejected]), operation
        end
        expect(ask("put_online", hostname: "new.example.com").refusal).to eq("Change ##{stopped.id} on shadetree's Cloudflare Access is open: finish it first.")
      end

      it "keeps its place while it is planned or applied, and when it is of several instances or empties a list" do
        %w[proposing applying].each do |state|
          stopped.update_columns(state:, approved_plan_hash: "h")
          expect(unprotect).to be_nil
        end
        stopped.update_columns(state: "failed", files: [ *stopped.files, { "access_list" => { "name" => "owner-only", "addresses" => [] } } ])
        expect(unprotect).to be_nil
        stopped.update_columns(files: [ stopped.files.first, { "access_control" => { "tenant" => "shadetree", "name" => "stg-shadetree", "hostnames" => [] } } ])
        expect(unprotect).to be_nil
        get change_request_path(stopped)
        expect(page.at_css("#access_way_out")).to be_nil
      end

      it "isn't passed when it runs again just then" do
        form = ask("unprotect", hostname: "odd.example.com")
        allow(form).to receive(:stopped_change).and_return(stopped)
        allow(stopped).to receive(:lock!) { stopped.tap { _1.state = "proposing" } }
        expect(form.submit!(actor: operator)).to be_nil
        expect(form.errors.full_messages).to eq([ "Change ##{stopped.id} is running again." ])
      end

      # Every way the second one can end. One of the two is open at any time, or what main has is in place.
      describe "and the one that took its place" do
        let(:second) { unprotect }

        def fail!(change, from: "proposing", **) = change.tap { _1.update_columns(state: from, approved_plan_hash: "h") }.failed!(from:, message: "no", **)

        it "fails before its merge, for good or not: the first is open again at once" do
          fail!(second)
          expect(states(stopped, second)).to eq(%w[failed failed])
          expect(stopped.failure.to_s).not_to include("Superseded")
          third = unprotect
          expect(states(stopped, second, third)).to eq(%w[superseded superseded proposing])
          fail!(third, from: "applying", final: true)
          expect(states(stopped, third)).to eq(%w[failed failed])
        end

        it "is rejected while its approved apply waits for CI: the first is open again" do
          second.update_columns(state: "applying", approved_plan_hash: "h", approved_head_sha: "b" * 40, approved_at: Time.current)
          allow(second).to receive(:stop_waiting_apply!).and_return(true)
          expect(second.reject!(actor: operator)).to be(true)
          expect(states(stopped, second)).to eq(%w[failed rejected])
        end

        it "is tried again: it takes the place again, but not while the first runs" do
          fail!(second)
          second.update_columns(replan_head_sha: "b" * 40, pr_number: 9)
          stopped.update_columns(state: "proposing")
          expect(second.plan_again!(actor: operator)).to be(false)
          stopped.update_columns(state: "failed")
          expect(second.plan_again!(actor: operator)).to be(true)
          expect(states(stopped, second)).to eq(%w[superseded proposing])
        end

        it "stops after its merge: it stays the open one, and gives way in its turn" do
          second.update!(merge_sha: "e" * 40, merged_at: Time.current)
          fail!(second, from: "applying")
          expect(states(stopped, second)).to eq(%w[superseded failed])
          third = ask("protect", hostname: "new.example.com").submit!(actor: operator)
          expect(states(stopped, second, third)).to eq(%w[superseded superseded proposing])
          expect(third.files.first.dig("access_control", "hostnames").pluck("hostname")).to eq(%w[app.example.com new.example.com])
          fail!(third)
          expect(states(stopped, second, third)).to eq(%w[superseded failed failed])
        end
      end
    end

    it "saves a policy unchanged while its sign-in isn't in place, with nothing to merge, and not once it is" do
      merged!(vm, [ host("app.example.com") ]).update!(state: "rejected") # as it could be, before
      again = -> { AccessControlRequest.new(instance: vm, operation: "edit", hostname: "app.example.com", allow: "owner-only", session: "24h").tap { |form| @change = form.submit!(actor: operator) } }
      again.call
      expect(@change).to have_attributes(title: "Set up app.example.com's sign-in", of_main?: true, sets_up_access?: true)
      get change_request_path(@change)
      expect(page.at_css("#no_files").text).to include("None: main has it already. There's nothing to merge.")
      expect(AccessControl.new(vm)).to have_attributes(hosts: [ have_attributes(hostname: "app.example.com") ])
      @change.update!(state: "applied")
      expect(AccessControl.new(vm).in_place?("app.example.com")).to be(true)
      expect(again.call.errors.full_messages).to eq([ "Nothing changes: pick another list or session." ])
    end

    it "edits a policy, adds and removes bypass paths, refusing the whole site, and removes protection with the name and a fresh code" do
      merged!(vm, [ host("shadetree.example.com", bypass: [ "/up" ]) ])
      list!("team", "owner@example.com", "helper@example.com")
      get tab_path(hostname: "shadetree.example.com", dialog: "policy")
      dump("access-policy")
      expect(dialog.at_css("#access_allow option[selected]")["value"]).to eq("owner-only")
      post access_control_policy_instance_path(vm), params: { access_control: { hostname: "shadetree.example.com", allow: "owner-only", session: "24h" } }
      expect(alert).to include("Nothing changes")
      post access_control_policy_instance_path(vm), params: { access_control: { hostname: "nowhere.example.com", allow: "team", session: "24h" } }
      expect(alert).to include("nowhere.example.com isn't protected on shadetree.")
      post access_control_policy_instance_path(vm), params: { access_control: { hostname: "shadetree.example.com", allow: "team", session: "720h" } }
      edit = ChangeRequest.last
      expect(edit.files.first.dig("access_control", "hostnames")).to eq([ host("shadetree.example.com", allow: "team", session: "720h", bypass: [ "/up" ]) ])
      edit.update!(state: "rejected")

      get tab_path(hostname: "shadetree.example.com", dialog: "bypass")
      dump("access-bypass")
      [ "/*", "/", "*", "//**" ].each do |path|
        post add_access_bypass_instance_path(vm), params: { access_control: { hostname: "shadetree.example.com", path: } }
        expect(alert).to include("This would open the whole site. To do that, remove protection instead.")
      end
      post add_access_bypass_instance_path(vm), params: { access_control: { hostname: "shadetree.example.com", path: "/up" } }
      expect(alert).to include("shadetree.example.com has the bypass path /up already.")
      checked!(apps: [ "shadetree.example.com/status" ])
      post add_access_bypass_instance_path(vm), params: { access_control: { hostname: "shadetree.example.com", path: "/status" } }
      expect(alert).to include("Cloudflare already has an Access application for shadetree.example.com/status, made outside op-works.")
      post add_access_bypass_instance_path(vm), params: { access_control: { hostname: "shadetree.example.com", path: "/webhooks/*" } }
      bypass = ChangeRequest.last
      expect(bypass).to have_attributes(title: "Bypass /webhooks/* on shadetree.example.com")
      expect(bypass.files.first.dig("access_control", "hostnames", 0, "bypass")).to eq(%w[/up /webhooks/*])
      bypass.update!(state: "rejected")

      get tab_path(hostname: "shadetree.example.com", dialog: "unbypass", path: "/up")
      expect(dialog.text).to include("Requests to /up on shadetree.example.com will need a sign-in again")
      post remove_access_bypass_instance_path(vm), params: { access_control: { hostname: "shadetree.example.com", path: "/nope" } }
      expect(alert).to include("shadetree.example.com has no bypass path /nope.")
      post remove_access_bypass_instance_path(vm), params: { access_control: { hostname: "shadetree.example.com", path: "/up" } }
      ChangeRequest.last.tap { expect(_1.files.first.dig("access_control", "hostnames", 0, "bypass")).to eq([]) }.update!(state: "rejected")

      get tab_path(hostname: "shadetree.example.com", dialog: "unprotect")
      dump("access-unprotect")
      expect(dialog.text).to include("Anyone on the internet will reach shadetree.example.com with no sign-in. Its 1 bypass path go too.")
      expect(dialog.at_css("form")["data-confirm-name-expected-value"]).to eq("shadetree.example.com")
      secret
      expect_second_factor_form(dialog.at_css("form"), "remove protection from shadetree.example.com", fill: { "confirm_name" => "shadetree.example.com" })
      post unprotect_access_control_instance_path(vm), params: { access_control: { hostname: "shadetree.example.com" }, confirm_name: "nope", second_factor_code: totp_code(secret) }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.text).to include("Nothing was done: type shadetree.example.com exactly to confirm.")
      post unprotect_access_control_instance_path(vm), params: { access_control: { hostname: "shadetree.example.com" }, confirm_name: "shadetree.example.com", second_factor_code: "000000" }
      expect(response).to have_http_status(:forbidden)
      expect(ChangeRequest.pending).to be_empty
      post unprotect_access_control_instance_path(vm), params: { access_control: { hostname: "shadetree.example.com" }, confirm_name: "shadetree.example.com", second_factor_code: totp_code(secret) }
      unprotect = ChangeRequest.last
      expect(response).to redirect_to(change_request_path(unprotect))
      expect(unprotect).to have_attributes(title: "Remove protection from shadetree.example.com", files: [ { "access_control" => { "tenant" => "shadetree", "name" => "shadetree", "hostnames" => [] } } ])
    end

    it "removes Cloudflare Access once nothing is protected, with the instance's name, taking variables.tf back for the root's last" do
      merged!(vm, [ host("shadetree.example.com") ])
      get tab_path(dialog: "remove")
      expect(dialog).to be_nil
      expect(page.at_css("#access_kept").text).to eq("Remove protection from every hostname first")
      expect(AccessControlRequest.new(instance: vm, operation: "remove").refusal).to eq("Remove protection from every hostname first.")
      merged!(vm, [])
      get tab_path(dialog: "remove")
      dump("access-remove")
      expect(dialog.text).to include("Removing deletes access_control_shadetree.tf")
      post remove_access_control_instance_path(vm), params: { confirm_name: "nope" }
      expect(response).to have_http_status(:unprocessable_content)
      post remove_access_control_instance_path(vm), params: { confirm_name: "shadetree" }
      change = ChangeRequest.last
      expect(change.files).to eq([ { "delete" => "tf-config/tenants/shadetree/access_control_shadetree.tf" },
                                   { "tenant_root" => { "tenant" => "shadetree", "file" => "variables.tf", "bucket" => "tf-state-example", "access" => false } } ])
      expect(change.roots).to eq([ "shadetree" ])
      get instance_path(vm, tab: "services")
      expect(page.css("li.c-sv").find { _1.at_css("strong").text == "Cloudflare Access" }.at_css(".stt").text).to start_with("Removing")
      change.update!(state: "applied", merge_sha: "f" * 40, merged_at: Time.current)
      get tab_path
      expect(page.css("nav.tabs a").map { _1.text.squish }).not_to include("Access Control")
      expect(AccessControlRequest.new(instance: vm, operation: "protect").refusal).to eq("Cloudflare Access isn't on shadetree.")
    end
  end

  # The owner's decision (2026-12-17), as for Cloudflare Tunnel: Retire takes Cloudflare Access with it, Move is refused.
  describe "retire and move" do
    let(:values) { { "name" => "shadetree", "network" => "tenant", "num_cpus" => 2, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian12_64Guest", "dns_zone" => "example.com", "disk_label" => "disk0" } }

    before do
      checked!
      list!("owner-only", "owner@example.com")
      [ vm, staging ].each { _1.update!(file_values: values.merge("name" => _1.name), observed_at: Time.current) }
    end

    it "deletes the access-control file in the retire, with variables.tf for the root's last, and the plan guard lets its Access go" do
      merged!(vm, [ host("shadetree.example.com") ])
      merged!(staging, [])
      change = RetireRequest.new(instance: vm).submit!(actor: operator)
      expect(change.files).to eq([ { "delete" => "tf-config/tenants/shadetree/instance_shadetree.tf" }, { "delete" => "tf-config/tenants/shadetree/access_control_shadetree.tf" } ])
      expect(change.paths.last).to eq("tf-config/tenants/shadetree/access_control_shadetree.tf")
      expect(AccessControl.new(staging).others_in_root).to be_empty # the retire takes shadetree's away
      change.update!(state: "rejected")

      staging_change = AccessControl.changes_for("shadetree", "stg-shadetree").last
      staging_change.update!(state: "applied", merge_sha: "f" * 40, merged_at: 1.minute.from_now)
      merged!(staging, []).update!(merged_at: 1.minute.from_now)
      ChangeRequest.propose!(root: "shadetree", kind: "access_control", title: "Remove", actor: operator, files: [ { "delete" => AccessControl.new(staging).path } ])
                   .update!(state: "applied", merge_sha: "e" * 40, merged_at: 2.minutes.from_now)
      change = RetireRequest.new(instance: vm).submit!(actor: operator)
      expect(change.files.last).to eq("tenant_root" => { "tenant" => "shadetree", "file" => "variables.tf", "bucket" => "tf-state-example", "access" => false })
      expect(change.file_operations.last.last.body).not_to include("access_allow_lists")
      expect(AccessControl.new(vm).card_state).to eq(:removing)

      # The plan guard: a retire may destroy its instance's Access resources with it.
      plan = Runs::TerraformPlan.new("resource_changes" => [
        { "address" => "module.shadetree.vsphere_virtual_machine.this", "module_address" => "module.shadetree", "mode" => "managed", "type" => "vsphere_virtual_machine", "change" => { "actions" => %w[delete] } },
        { "address" => %(module.access_control_shadetree.cloudflare_zero_trust_access_application.host["shadetree.example.com"]), "module_address" => "module.access_control_shadetree", "mode" => "managed",
          "type" => "cloudflare_zero_trust_access_application", "change" => { "actions" => %w[delete] } }
      ], "configuration" => { "root_module" => { "module_calls" => { "shadetree" => { "source" => "../../modules/vm" } } } },
         "prior_state" => { "values" => { "root_module" => { "child_modules" => [ { "address" => "module.shadetree", "resources" => [ { "mode" => "managed", "type" => "vsphere_virtual_machine", "values" => {} } ] } ] } } })
      expect { Runs::ApplyJob.new.send(:refuse_unexpected_plan!, plan, change) }.not_to raise_error

      bad = ChangeRequest.new(root: "shadetree", kind: "retire", title: "Retire", files: [ { "delete" => "tf-config/tenants/shadetree/instance_shadetree.tf" }, { "delete" => "tf-config/tenants/shadetree/access_control_shadetree.tf" },
                                                                                       { "tenant_root" => { "tenant" => "shadetree", "file" => "variables.tf", "bucket" => "tf-state-example", "access" => true } } ],
                                **ChangeRequest.requested_by(operator))
      expect(bad).not_to be_valid
      expect(bad.errors[:files].join).to include("and its access-control file")
      other = ChangeRequest.new(root: "shadetree", kind: "retire", title: "Retire", files: [ { "delete" => "tf-config/tenants/shadetree/instance_shadetree.tf" },
                                                                                           { "delete" => "tf-config/tenants/shadetree/access_control_other.tf" } ], **ChangeRequest.requested_by(operator))
      expect(other).not_to be_valid # another instance's file isn't a retire's to delete
    end

    it "doesn't race variables.tf: an install waits for an open retire that rewrites it, and a retire for an open install in its root" do
      merged!(vm, [])
      retire = RetireRequest.new(instance: vm).submit!(actor: operator)
      expect(retire.files.last).to include("tenant_root")
      expect(AccessControlRequest.new(instance: staging, operation: "install").refusal).to eq("Change ##{retire.id} writes shadetree's variables.tf for Cloudflare Access: approve or reject it first.")
      retire.update!(state: "rejected")

      install = AccessControlRequest.new(instance: staging, operation: "install").submit!(actor: operator)
      expect(install).to be_a(ChangeRequest)
      expect(RetireRequest.new(instance: vm).refusal).to eq("Change ##{install.id} adds Cloudflare Access in shadetree's root, whose variables.tf retiring shadetree rewrites: finish it first.")
      install.update!(state: "applied", merge_sha: "9" * 40, merged_at: 1.minute.from_now)
      expect(AccessControl.new(vm).retire_files).to eq([ { "delete" => "tf-config/tenants/shadetree/access_control_shadetree.tf" } ]) # another file stays: variables stay
    end

    it "retires an instance with Cloudflare Tunnel and Cloudflare Access in order, and the guard lets only what it deletes go" do
      merged!(vm, [])
      files = [ { "delete" => "tf-config/tenants/shadetree/instance_shadetree.tf" }, { "delete" => Generated::TunnelFile.path_for("shadetree", "shadetree") },
                { "delete" => "tf-config/tenants/shadetree/access_control_shadetree.tf" },
                { "tenant_root" => { "tenant" => "shadetree", "file" => "variables.tf", "bucket" => "tf-state-example", "access" => false } } ]
      both = ChangeRequest.new(root: "shadetree", kind: "retire", title: "Retire", files:, **ChangeRequest.requested_by(operator))
      expect(both).to be_valid
      expect([ both.deletes_tunnel?, both.deletes_access_control? ]).to eq([ true, true ])
      expect(ChangeRequest.new(root: "shadetree", kind: "retire", title: "Retire", files: [ files[0], files[2], files[1] ], **ChangeRequest.requested_by(operator))).not_to be_valid # out of order

      job = Runs::ApplyJob.new
      plan = ->(*addresses) { Runs::TerraformPlan.new("resource_changes" => addresses.map { { "address" => _1, "mode" => "managed", "type" => "x", "change" => { "actions" => %w[delete] } } }) }
      deletes = plan.(%(module.tunnel_shadetree.cloudflare_zero_trust_tunnel_cloudflared.this), %(module.access_control_shadetree.cloudflare_zero_trust_access_application.host["a.example.com"]))
      expect { job.send(:refuse_tunnel_retire!, deletes, both) }.not_to raise_error
      only_vm = ChangeRequest.new(root: "shadetree", kind: "retire", title: "Retire", files: [ files[0] ], **ChangeRequest.requested_by(operator)).tap(&:valid?)
      expect { job.send(:refuse_tunnel_retire!, plan.(%(module.access_control_shadetree.cloudflare_zero_trust_access_policy.allow["owner-only"])), only_vm) }
        .to raise_error(Runs::Failure, /would delete module.access_control_shadetree.*which this retire never does/)
      # Another instance's module whose name starts with this one's is never this retire's.
      expect { job.send(:refuse_tunnel_retire!, plan.(%(module.access_control_shadetree-2.cloudflare_zero_trust_access_application.host["b.example.com"])), only_vm) }.not_to raise_error
    end

    it "tells an access_control change's module from another whose name starts the same (access_control_aa and _aab)" do
      change = ChangeRequest.new(root: "shadetree", kind: "access_control", title: "aa", files: [ { "access_control" => { "tenant" => "shadetree", "name" => "aa", "hostnames" => [] } } ])
      plan = ->(address) { Runs::TerraformPlan.new("resource_changes" => [ { "address" => address, "mode" => "managed", "type" => "x", "change" => { "actions" => %w[create] } } ]) }
      job = Runs::ProposeJob.new
      expect { job.send(:refuse_access_control_plan!, plan.(%(module.access_control_aa.cloudflare_zero_trust_access_application.host["a.example.com"])), change) }.not_to raise_error
      expect { job.send(:refuse_access_control_plan!, plan.(%(module.access_control_aab.cloudflare_zero_trust_access_application.host["b.example.com"])), change) }
        .to raise_error(Runs::Failure, /also create module.access_control_aab/)
    end

    it "refuses a retire while its Cloudflare Access has a change open, or the State bucket is missing for the root's last; and refuses a move" do
      merged!(vm, [])
      AccessControlRequest.new(instance: vm, operation: "protect", hostname: "x.example.com", allow: "owner-only", session: "24h").submit!(actor: operator)
      expect(RetireRequest.new(instance: vm).refusal).to start_with("shadetree's Cloudflare Access has a change waiting")
      expect(MoveRequest.new(instance: vm).refusal).to eq("Remove Cloudflare Access first.")
      ChangeRequest.pending.update_all(state: "rejected")
      Integration.for("state_bucket").update_columns(settings: {})
      expect(RetireRequest.new(instance: vm).refusal).to start_with("Set up the State bucket")
      expect(MoveRequest.new(instance: vm).refusal).to eq("Remove Cloudflare Access first.")
      expect(MoveRequest.new(instance: staging).refusal).not_to eq("Remove Cloudflare Access first.")
    end
  end

  it "shows an unfinished save waiting again with no Reject: approve it, or save the list again" do
    list!("owner-only", "owner@example.com")
    change = ChangeRequest.create!(root: "shadetree", kind: "access_list", title: "Save allow list owner-only", state: "waiting_for_approval", plan_hash: "h" * 64, head_sha: "a" * 40,
                                   files: [ { "access_list" => { "name" => "owner-only", "addresses" => %w[owner@example.com helper@example.com], "roots" => [ "shadetree" ] } } ],
                                   apply_run: Run.create!(job_type: "apply", parameters: { "root" => "shadetree" }, root: "shadetree", state: "failed", failure_reason: "error", **Run.starter_columns(operator)),
                                   **ChangeRequest.requested_by(operator))
    get change_request_path(change)
    expect(page.at_css("#unfinished_save").text).to eq("This was started before, so it can't be rejected.")
    expect(page.css("form[action='#{reject_change_request_path(change)}']")).to be_empty
    post reject_change_request_path(change)
    expect(change.reload.state).to eq("waiting_for_approval")
  end

  describe "allow lists" do
    before do
      checked!
      list!("owner-only", "owner@example.com")
      merged!(vm, [ host("shadetree.example.com"), host("app.shadetree.example.com") ])
    end

    it "edits a list in the dialog, then opens a change with no pull request whose plans pass the new addresses; an unused list saves at once" do
      get tab_path(dialog: "list", list: "owner-only")
      expect(dialog.at_css("#service_dialog_title").text).to eq("Allow list owner-only")
      expect(dialog.text).to include("Used by 2 hostnames", "Needs approval")
      post access_list_instance_path(vm), params: { op: "add", access_list: { name: "owner-only", emails: [ "owner@example.com" ], new_email: "nope" } }
      expect(page.text).to include("nope isn't an email address.")
      post access_list_instance_path(vm), params: { op: "add", access_list: { name: "owner-only", emails: [ "owner@example.com" ], new_email: "Helper@Example.com" } }
      dump("access-list")
      expect(dialog.css("tbody tr").map { _1.text.squish }).to eq([ "owner@example.com Remove", "helper@example.com Added, not saved Remove" ])
      expect(dialog.css("input[name='access_list[emails][]']").map { _1["value"] }).to eq(%w[owner@example.com helper@example.com])
      expect(dialog.css("button[name='access_list[remove_email]']").map { _1["value"] }).to eq(%w[owner@example.com helper@example.com])
      expect(dialog.css("button[name=op]").map { _1["value"] }).to eq(%w[add add]) # never an address in op
      logged = captured_log do
        post access_list_instance_path(vm), params: { access_list: { name: "owner-only", emails: %w[owner@example.com helper@example.com], remove_email: "owner@example.com" } }
      end
      expect(logged).to include("[FILTERED]") # the request log's email filter hides every address (FR-S.4)
      expect(logged).not_to include("example.com")
      expect(dialog.css("tbody tr").map { _1.text.squish }).to eq([ "helper@example.com Added, not saved Remove", "owner@example.com Removed, not saved" ])
      post access_list_instance_path(vm), params: { access_list: { name: "owner-only", emails: %w[helper@example.com], remove_email: "helper@example.com" } }
      expect(response).to redirect_to(tab_path(dialog: "last", list: "owner-only"))

      post access_list_instance_path(vm), params: { access_list: { name: "owner-only", emails: %w[owner@example.com] } }
      expect(alert).to include("Nothing changes")
      post access_list_instance_path(vm), params: { access_list: { name: "owner-only", emails: %w[owner@example.com helper@example.com] } }
      change = ChangeRequest.last
      expect(response).to redirect_to(change_request_path(change))
      expect(change).to have_attributes(kind: "access_list", root: "shadetree", target_path: "access_list/owner-only", paths: [], roots: [ "shadetree" ], pr_number: nil,
                                        files: [ { "access_list" => { "name" => "owner-only", "addresses" => %w[owner@example.com helper@example.com], "roots" => [ "shadetree" ] } } ])
      expect(AccessAllowList.find_by!(name: "owner-only").addresses).to eq([ "owner@example.com" ]) # only once applied
      get change_request_path(change)
      dump("access-list-change")
      expect(page.at_css("#access_list_change").text.squish).to eq("1 address added +Added helper@example.com")
      expect(page.at_css("#no_files").text).to include("an allow list's addresses are kept in the console")
      post access_list_instance_path(vm), params: { access_list: { name: "owner-only", emails: %w[owner@example.com other@example.com] } }
      expect(alert).to include("Change ##{change.id} on allow list owner-only is open")
      change.update!(state: "waiting_for_approval", plan_hash: "h" * 64)
      get change_request_path(change)
      expect(page.at_css("#no_files").text).to end_with("There's nothing to merge.")

      post access_list_instance_path(vm), params: { op: "new", access_list: { name: "team", new_email: "team@example.com" } }
      expect(response).to redirect_to(tab_path)
      expect(AccessAllowList.find_by!(name: "team").addresses).to eq([ "team@example.com" ])
      get tab_path(dialog: "new_list")
      dump("access-new-list")
      post access_list_instance_path(vm), params: { op: "new", access_list: { name: "team", new_email: "x@example.com" } }
      expect(alert).to include("An allow list named team exists already.")
      post access_list_instance_path(vm), params: { op: "new", access_list: { name: "Bad Name", new_email: "x@example.com" } }
      expect(alert).to include("Name the list")
      post access_list_instance_path(vm), params: { op: "new", access_list: { name: "solo", new_email: "" } }
      expect(alert).to include("Add an email address.")
      post access_list_instance_path(vm), params: { access_list: { name: "team", emails: %w[team@example.com more@example.com] } }
      expect(response).to redirect_to(tab_path) # no hostname uses it: saved at once
      expect(AccessAllowList.find_by!(name: "team").addresses).to eq(%w[more@example.com team@example.com])
      post access_list_instance_path(vm), params: { access_list: { name: "team", emails: [] } }
      expect(alert).to include("An empty list lets no one in")
      post access_list_instance_path(vm), params: { access_list: { name: "team", emails: Array.new(101) { "a#{_1}@example.com" } } }
      expect(alert).to include("100 addresses at most")
      post access_list_instance_path(vm), params: { access_list: { name: "ghost", emails: [ "a@example.com" ] } }
      expect(alert).to include("There is no allow list named ghost.")
      expect(AuditEvent.where(action: "access_list.saved").count).to eq(2)
    end

    it "removes a list's last address by removing protection from the hostnames that use it, with the name and a new code" do
      secret
      get tab_path(dialog: "last", list: "owner-only")
      dump("access-last")
      expect(dialog.css("ul li").map(&:text)).to eq(%w[shadetree.example.com app.shadetree.example.com])
      expect(dialog.at_css("button[type=submit]").text).to eq("Remove and unprotect 2")
      expect_second_factor_form(dialog.at_css("form"), "remove the last address from owner-only", fill: { "confirm_name" => "owner-only" })
      post empty_access_list_instance_path(vm), params: { access_list: { name: "owner-only" }, confirm_name: "owner", second_factor_code: totp_code(secret) }
      expect(response).to have_http_status(:unprocessable_content)
      post empty_access_list_instance_path(vm), params: { access_list: { name: "owner-only" }, confirm_name: "owner-only", second_factor_code: totp_code(secret) }
      change = ChangeRequest.last
      expect(response).to redirect_to(change_request_path(change))
      expect(change).to have_attributes(kind: "access_control", title: "Remove the last address from owner-only, and protection from 2 hostnames",
                                        files: [ { "access_control" => { "tenant" => "shadetree", "name" => "shadetree", "hostnames" => [] } },
                                                 { "access_list" => { "name" => "owner-only", "addresses" => [] } } ])
      expect(change.access_list).to eq("name" => "owner-only", "addresses" => [])
      expect(change.paths).to eq([ "tf-config/tenants/shadetree/access_control_shadetree.tf" ])
      get change_request_path(change)
      expect(page.at_css("#access_list_change").text.squish).to eq("1 address removed −Removed owner@example.com Removed people lose access")
      expect(AccessListRequest.new(operation: "empty", name: "owner-only").tap(&:valid?).errors.full_messages.first).to include("Change ##{change.id} on allow list owner-only is open")

      change.update!(state: "rejected")
      list!("pair", "a@example.com", "b@example.com")
      expect(AccessListRequest.new(operation: "empty", name: "pair").tap(&:valid?).errors.full_messages).to eq([ "pair has more than one address: remove the others first." ])
      list!("unused", "c@example.com")
      expect(AccessListRequest.new(operation: "empty", name: "unused").submit!(actor: operator)).to eq(:saved)
      expect(AccessAllowList.find_by!(name: "unused").addresses).to be_empty
      merged!(vm, [ host("shadetree.example.com") ], applied: false)
      expect(AccessListRequest.new(operation: "empty", name: "owner-only").tap(&:valid?).errors.full_messages.first).to include("on shadetree's Cloudflare Access is open")
      expect(AccessListRequest.new(operation: "bogus", name: "owner-only").tap(&:valid?).errors.full_messages).to eq([ "Unknown operation." ])
      expect(AccessControlRequest.new(instance: vm, operation: "bogus").tap(&:valid?).errors.full_messages).to eq([ "Unknown operation." ])
    end
  end
end
