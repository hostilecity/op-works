require "rails_helper"

# Move to another tenant (TENANT-MOVE, ADR 0023 point 5; mockups instance-move.html, instance-move-run.html): the
# Settings tab's section, offered with its warnings, refused, and in progress; and the move's change page in each of its
# states, with Resume, Revert, Abandon and the tidy change.
#
# MOVE_DUMPS=<folder> saves each page as it renders, for the pull request's screenshots.
RSpec.describe "Move to another tenant", :signed_in, type: :request do
  include ActiveJob::TestHelper

  let!(:totp_secret) { enrol_second_factor(operator).first }
  let!(:ci) { new_tenant!("ci", posture: "protected", vlan_id: 2701, subnet: "10.27.192.0/28", interface_identifier: "opt9", root_written: true) }
  let(:values) do
    { "name" => "sandbox", "network" => "public", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 20, "guest_id" => "debian11_64Guest", "dns_zone" => "hostilecity.net",
      "disk_label" => "Hard disk 1", "fleet_agent" => true }
  end
  let!(:sandbox) do
    Instance.create!(tenant: "legacy/fleet", name: "sandbox", address: "module.sandbox", in_git: true, in_state: true, ipv4: "10.28.0.22", dns_name: "sandbox-vm.hostilecity.net",
                     network: "public", power_state: "on", file_values: values, observed_at: Time.current, disk_label: "Hard disk 1", disk_count: 1, num_cpus: 1, memory_mb: 2048, disk_gb: 20)
  end
  let(:egress) { [ { "id" => "e000001", "alias" => "github_web", "ports" => "443", "protocol" => "TCP" }, { "id" => "e000002", "alias" => "smtp_relay", "ports" => "587", "protocol" => "TCP" } ] }

  def page = Nokogiri::HTML(response.body)

  def card = page.at_css("section#move")

  # The move section's table rows, as "cell | cell | cell".
  def rows = card.css("tbody tr").map { |row| row.css("td").map { _1.text.squish }.join(" | ") }

  def dump(name)
    return unless ENV["MOVE_DUMPS"]

    FileUtils.mkdir_p(ENV["MOVE_DUMPS"])
    File.write(File.join(ENV["MOVE_DUMPS"], "#{name}.html"), response.body)
  end

  def access!(name, state)
    ChangeRequest.create!(root: "network", title: "#{name}'s access", kind: "access", state: "applied", merge_sha: "d" * 40, merged_at: 1.day.ago, **ChangeRequest.requested_by(operator),
                          files: [ { "access" => { "name" => name, "state" => state } } ])
  end

  def vm!(name, tenant:, network:, **attributes)
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, network:, power_state: "on", dns_name: "#{name}-vm.hostilecity.net", observed_at: Time.current, **attributes)
  end

  # The move as its propose run leaves it, waiting for approval with three plans; state and step as given.
  def move!(state: "waiting_for_approval", step: nil, merged: false, target_state: nil)
    form = MoveRequest.new(instance: sandbox, target: "ci")
    change = form.submit!(actor: operator) or raise(form.errors.full_messages.to_sentence)
    files = change.files.map { _1.key?("import") ? { "import" => _1["import"].merge("record_id" => MovePlans::RECORD_ID) } : _1 }
    plan = Run.create!(job_type: "propose", parameters: { "root" => "ci", "change_request" => change.id }, root: "ci", state: "succeeded", **Run.starter_columns(operator),
                       summary: "ci: 2 to import, 0 to add, 2 to change, 0 to destroy. fleet (Legacy): 0 to add, 0 to change, 0 to destroy, 2 to forget. network: 0 to add, 1 to change, 1 to destroy.")
    change.update_columns(files:, plan_run_id: plan.id, plan_hash: "f" * 64, head_sha: "b" * 40, base_sha: "a" * 40, pr_number: 241, state:, move_step: step, move_target_state: target_state,
                          move_checked_at: (Time.current if target_state), **(merged ? { merge_sha: "c" * 40, merged_at: 5.minutes.ago, approved_plan_hash: "f" * 64, approved_head_sha: "b" * 40,
                                                                                          approved_by_label: operator.email, approved_at: 6.minutes.ago } : {}))
    RootHold.take!(change, change.roots) if merged && %w[failed applying].include?(state)
    if merged
      apply = Run.create!(job_type: "apply", parameters: { "root" => "ci", "change_request" => change.id }, root: "ci", state: state == "applying" ? "running" : "failed",
                          failure_reason: (state == "applying" ? nil : "exit_status"), **Run.starter_columns(operator))
      change.update_columns(apply_run_id: apply.id)
    end
    change.update_columns(failure: "terraform exited with status 1") if state == "failed"
    change.reload
  end

  before do
    infrastructure_app!("hostilecity/op-works", actor: operator)
    access!("sandbox", { "network" => "public", "host" => "sandbox-vm.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => egress })
    InstanceService.create!(tenant: "legacy/fleet", name: "sandbox", state: "generated", services: { "postgres" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
  end

  describe "the Settings tab" do
    it "offers the move into a target picked from the ready new tenants, with what changes, the files and the warnings" do
      db = vm!("fleet-db", tenant: "ci", network: "tenant")
      access!(db.name, { "network" => "tenant", "tenant" => "ci", "host" => "fleet-db-vm.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => [ egress.last.merge("id" => "e00000a") ] })
      vm!("security", tenant: "legacy/shadetree", network: "public")
      new_tenant!("web", posture: "public", state: "creating")
      new_tenant!("ops", posture: "private", root_written: false)

      get instance_path(sandbox, tab: "settings")
      dump("move-form")
      expect(card.at_css("h2").text).to eq("Move to another tenant")
      options = card.css("select#move_target option").map { [ _1.text, _1["value"], _1["disabled"].present?, _1["selected"].present? ] }
      expect(options).to eq([ [ "ci: protected, 10.27.192.0/28, 12 addresses left", "ci", false, true ],
                              [ "ops: private, #{Tenant.find_by(key: 'ops').cidr}, 13 addresses left (its root isn't written yet)", "ops", true, false ],
                              [ "web: public, #{Tenant.find_by(key: 'web').cidr}, 13 addresses left (creating)", "web", true, false ] ])
      text = card.text.squish
      expect(rows).to include("Subnet | Legacy public /24 | VLAN 2701, 10.27.192.0/28 (protected)", "Address | 10.28.0.22 | The next free from ci's DHCP, in 10.27.192.2–10.27.192.14",
                              "Terraform root | tf-config/projects/fleet | tf-config/tenants/ci",
                              "DNS name | sandbox-vm.hostilecity.net | sandbox-vm.hostilecity.net, unchanged: only its address changes",
                              "tf-config/tenants/ci/import_sandbox.tf | Imports the instance and its DNS record into ci's state, in the same apply that moves its card",
                              "tf-config/tenants/ci/instance_sandbox.services.yml | Its services and inputs, moved unchanged",
                              "tf-config/projects/fleet/instance_sandbox.tf | Deleted, with its services file",
                              "tf-config/projects/fleet/removed_sandbox.tf | Takes the instance out of fleet (Legacy)'s state without destroying it (destroy = false)",
                              "tf-config/projects/network/access_sandbox.tf | Its egress becomes tenant ci's: a new rule for github_web on 443/tcp; none for smtp_relay on 587/tcp, which ci already allows.")
      expect(text).to include("The instance sandbox is in legacy tenant fleet (Legacy) Legacy, on the legacy public /24, where OPNsense can't filter traffic between it and its neighbours.",
                              "Apply tenant ci's root: import the instance and its record, and move its card to t_ci.",
                              "Its address changes from 10.28.0.22.", "fleet-cmdb's host record", "TRUSTED_PROXIES",
                              "Tenant ci's instances gain sandbox's egress: fleet-db.", "every instance in tenant ci may reach github_web on 443/tcp",
                              "Sharing the legacy public /24 with it today, and reaching it directly: security. After the move that traffic crosses OPNsense and needs a grant.")
      # Into a protected tenant from a legacy /24: no HTTP/HTTPS out any more (ADR 0024), a warning, not a refusal.
      expect(card.at_css("#move_web_warning").text.squish).to eq("ci is protected: no HTTP/HTTPS out; add its outbound rules first.")
      form = card.css("form").last
      expect(form["action"]).to eq(move_instance_path(sandbox))
      expect(form.at_css("input[name=move_target]")["value"]).to eq("ci")
      expect(form.at_css("button").text).to eq("Open pull request")

      post move_instance_path(sandbox, move_target: "ci", confirm_name: "sandbx")
      expect(response).to have_http_status(:unprocessable_content)
      expect(card.at_css("#confirm_move_name_error").text).to include("Nothing was done: type sandbox exactly to confirm.")
      expect(ChangeRequest.where(kind: "move")).to be_empty

      post move_instance_path(sandbox, move_target: "ci", confirm_name: "sandbox")
      change = ChangeRequest.find_by!(kind: "move")
      expect(response).to redirect_to(change_request_path(change))
      expect(flash[:notice]).to eq("Moving sandbox into tenant ci. The worker is opening the pull request and planning its three roots.")
      expect(change).to have_attributes(root: "ci", source_root: "legacy/fleet", state: "proposing")
      expect(Run.where(job_type: "propose").sole.parameters).to eq("root" => "ci", "change_request" => change.id)
      expect(AuditEvent.where(action: Audit::Actions::CHANGE_PROPOSED).last.changeset).to include("from" => "legacy/fleet", "to" => "ci", "address" => "10.28.0.22")

      get instance_path(sandbox, tab: "settings")
      expect(card.text.squish).to include("A move into tenant ci is open", "Change ##{change.id} moves sandbox into tenant ci.")
    end

    # A rebuilt instance (VOLUME-REBUILD): its static MAC address goes with it; the marker and the image, which only a
    # created instance has, don't.
    it "keeps a rebuilt instance's static MAC address in the target's file" do
      sandbox.update!(disk_label: "disk0", file_values: values.merge("disk_label" => "disk0", "image_ovf" => "/rails/storage/images/debian13.ova", "rebuild" => "42",
                                                                     "mac_address" => "00:50:56:00:00:2a"))
      change = MoveRequest.new(instance: sandbox, target: "ci").submit!(actor: operator)
      written = change.files.filter_map { _1["write"] }.sole
      expect(written).to include("name" => "sandbox", "network" => "tenant", "mac_address" => "00:50:56:00:00:2a")
      expect(written.keys).not_to include("rebuild", "image_ovf")
      expect(change.file_operations.map { _2.try(:content).to_s }.grep(/mac_address += "00:50:56:00:00:2a"/).size).to eq(1)
    end

    it "shows why the target picked can't take it, and refuses a post to it" do
      get instance_path(sandbox, tab: "settings", move_target: "legacy/fleet")
      expect(card.at_css("#move_refused").text).to eq("sandbox can't move into fleet (Legacy): it's a legacy tenant, which takes no instances.")
      get instance_path(sandbox, tab: "settings", move_target: "nope")
      expect(card.at_css("#move_refused").text).to eq("sandbox can't move into nope: there's no such tenant.")
      ci.update!(state: "awaiting_assignment")
      get instance_path(sandbox, tab: "settings", move_target: "ci")
      expect(card.at_css("#move_refused").text).to eq("sandbox can't move into ci: its tenant is awaiting assignment.")
      expect(card.text).to include("None of these tenants can take sandbox now") if card.at_css("#move_refused").nil?
      ci.update!(state: "ready", root_written: false)
      get instance_path(sandbox, tab: "settings", move_target: "ci")
      expect(card.at_css("#move_refused").text).to eq("sandbox can't move into ci: its root isn't written yet.")
      get instance_path(sandbox, tab: "settings")
      expect(card.text).to include("None of these tenants can take sandbox now: each says why.")
      ci.update!(root_written: true)
      13.times { |i| vm!("vm#{i}", tenant: "ci", network: "tenant") }
      get instance_path(sandbox, tab: "settings", move_target: "ci")
      expect(card.at_css("#move_refused").text).to eq("sandbox can't move into ci: its tenant is full (13 instances).")
      Instance.where(tenant: "ci").delete_all
      Instance.create!(tenant: "ci", name: "sandbox", address: "module.sandbox", removed_at: 1.day.ago)
      get instance_path(sandbox, tab: "settings", move_target: "ci")
      expect(card.at_css("#move_refused").text).to eq("An instance named sandbox is already in tenant ci's records: a move keeps its name, so it can't go there.")
      Instance.where(tenant: "ci").delete_all
      access!("sandbox", { "network" => "public", "host" => "sandbox-vm.hostilecity.net", "exposures" => { "web" => { "ports" => [ "443" ], "protocol" => "TCP" } },
                           "grants" => [ { "id" => "g000001", "exposure" => "web", "from" => "internet", "wan_port" => 8443 } ], "egress" => [] })
      get instance_path(sandbox, tab: "settings", move_target: "ci")
      dump("move-refused-target")
      expect(card.at_css("#move_refused").text).to eq("Tenant ci is protected, which takes no grants from the internet: revoke web from the internet on the Access tab first.")
      post move_instance_path(sandbox, move_target: "ci", confirm_name: "sandbox")
      expect(response).to have_http_status(:unprocessable_content)
      expect(ChangeRequest.where(kind: "move")).to be_empty
      # A private tenant takes grants only from protected tenants (ADR 0024): a legacy /24's isn't one.
      ci.update!(posture: "private")
      access!("sandbox", { "network" => "public", "host" => "sandbox-vm.hostilecity.net", "exposures" => { "web" => { "ports" => [ "443" ], "protocol" => "TCP" } },
                           "grants" => [ { "id" => "g000002", "exposure" => "web", "from" => "network", "source" => "protected" } ], "egress" => [] })
      get instance_path(sandbox, tab: "settings", move_target: "ci")
      expect(card.at_css("#move_refused").text).to eq("Tenant ci is private, which takes grants only from protected tenants: revoke web from network protected on the Access tab first.")
    end

    it "refuses the console's own VM, a VM powered off or with volumes, an open change or a hold on its roots, and grants from it" do
      console = vm!("console", tenant: "legacy/platform", network: "protected", file_values: values.merge("name" => "console"), num_cpus: 1, memory_mb: 2048, disk_gb: 20)
      get instance_path(console, tab: "settings")
      dump("move-refused-console")
      expect(card.text.squish).to include("Can't move now", "console runs the console's worker, which a move would cut off mid-run: the owner moves it by hand with the runbook, " \
                                                             "with the same files and steps.")
      expect(card.at_css("a[href='#{MoveRequest::RUNBOOK_URL}']").text).to eq("Read the runbook")

      refusal = -> { get(instance_path(sandbox, tab: "settings")) && card.at_css("p.hint").text }
      sandbox.update!(power_state: "off")
      expect(refusal.()).to eq("sandbox is powered off: start it first, since the move waits for its new address.")
      sandbox.update!(power_state: "on", disk_count: 2)
      expect(refusal.()).to eq("sandbox owns volumes, which don't move with it yet.")
      sandbox.update!(disk_count: 1)
      InstanceService.find_by(name: "sandbox").update!(state: "edited")
      expect(refusal.()).to eq("sandbox's services file was edited by hand, so the console can't move it: convert it first.")
      InstanceService.find_by(name: "sandbox").update!(state: "generated")
      sandbox.update!(file_values: values.except("disk_label"))
      expect(refusal.()).to eq("Its disk label isn't known yet: refresh, then move sandbox.")
      sandbox.update!(file_values: nil)
      expect(refusal.()).to eq("tf-config/projects/fleet/instance_sandbox.tf is hand-written: convert it to the generated form first, in a pull request whose plan shows no changes, then move sandbox.")
      sandbox.update!(file_values: values, in_state: false)
      expect(refusal.()).to eq("sandbox isn't created yet: it moves once main is applied.")
      sandbox.update!(in_state: true)

      open = ChangeRequest.create!(root: "network", title: "web's access", kind: "access", **ChangeRequest.requested_by(operator), files: [ { "delete" => Generated::AccessFile.path_for("web") } ])
      expect(refusal.()).to eq("Change ##{open.id} is open on the network project: finish it first.")
      open.update!(state: "rejected")
      other = vm!("other", tenant: "legacy/shadetree", network: "public", file_values: values.merge("name" => "other"), num_cpus: 1, memory_mb: 2048, disk_gb: 20)
      move = MoveRequest.new(instance: other, target: "ci").submit!(actor: operator)
      expect(refusal.()).to eq("Change ##{move.id} is open on the network project: finish it first.")
      move.update_columns(state: "failed", merge_sha: "c" * 40)
      RootHold.take!(move, move.roots)
      expect(refusal.()).to eq("The network project is held by move ##{move.id} (other): resume or finish it first.")
      RootHold.release!(move)
      move.update_columns(state: "superseded")

      access!("web", { "network" => "public", "host" => "web-vm.hostilecity.net", "exposures" => { "http" => { "ports" => [ "80" ], "protocol" => "TCP" } },
                       "grants" => [ { "id" => "g000002", "exposure" => "http", "from" => "instance", "source" => "sandbox", "source_host" => "sandbox-vm.hostilecity.net", "source_network" => "public" } ],
                       "egress" => [] })
      expect(refusal.()).to eq("sandbox is the source of grants on web, rules that match its current address and would stop once it moves: grant from its new tenant on each, revoke these, then move it.")
    end

    it "says there's no tenant to move into, and what a new tenant's VM loses" do
      ci.destroy!
      get instance_path(sandbox, tab: "settings")
      expect(card.text.squish).to include("No new tenant to move sandbox into yet: create one on Tenants first.")

      ci2 = new_tenant!("ci", posture: "protected", interface_identifier: "opt9", root_written: true)
      new_tenant!("web", posture: "public", root_written: true)
      app = vm!("app", tenant: "ci", network: "tenant", file_values: values.merge("name" => "app", "network" => "tenant"), num_cpus: 1, memory_mb: 2048, disk_gb: 20)
      peer = vm!("peer", tenant: "ci", network: "tenant")
      access!("app", { "network" => "tenant", "tenant" => "ci", "host" => "app-vm.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => egress.first(1) })
      access!("peer", { "network" => "tenant", "tenant" => "ci", "host" => "peer-vm.hostilecity.net", "exposures" => { "http" => { "ports" => [ "80" ], "protocol" => "TCP" } },
                        "grants" => [ { "id" => "g000003", "exposure" => "http", "from" => "tenant", "source" => "ci" } ], "egress" => [] })
      get instance_path(app, tab: "settings")
      text = card.text.squish
      expect(card.css("select#move_target option").map(&:text)).to eq([ "web: public, #{Tenant.find_by(key: 'web').cidr}, 13 addresses left" ])
      expect(rows).to include("Subnet | Tenant ci's /28 | VLAN #{Tenant.find_by(key: 'web').vlan_id}, #{Tenant.find_by(key: 'web').cidr} (public)", "Address | unknown | The next free from web's DHCP, in #{Tenant.find_by(key: 'web').pool_range.join('–')}",
                              "tf-config/projects/network/access_app.tf | Its egress becomes tenant web's: a new rule for github_web on 443/tcp.")
      expect(text).to include("The instance app is in tenant ci, on its network.", "Tenant ci loses egress to github_web on 443/tcp, which only app's access file holds.",
                              "Sharing its tenant with it today, and reaching it directly: peer.", "Grants from tenant ci on peer no longer cover app once it moves.")
      expect(card.at_css("#move_web_warning")).to be_nil # into a public tenant: web out built in
      Tenant.find_by!(key: "web").update!(posture: "private")
      get instance_path(app, tab: "settings")
      expect(card.at_css("#move_web_warning")).to be_nil # from a protected tenant: it had no web out to lose
      ci2.update!(posture: "public")
      get instance_path(app, tab: "settings")
      expect(card.at_css("#move_web_warning").text.squish).to eq("web is private: no HTTP/HTTPS out; add its outbound rules first.")
      expect(ci2.key).to eq("ci")
    end
  end

  describe "the move's change page" do
    it "shows the three plans for approval, and checks the move again at approval" do
      change = move!
      get change_request_path(change)
      dump("move-run-waiting")
      expect(page.text).to include("Needs you", "Move sandbox to ci", "ci: 2 to import, 0 to add, 2 to change, 0 to destroy. fleet (Legacy): 0 to add, 0 to change, 0 to destroy, 2 to forget.",
                                   "tf-config/tenants/ci/import_sandbox.tf", "tf-config/projects/fleet/removed_sandbox.tf")
      expect(page.at_css("#move_step_1").text.squish).to start_with("1. Apply tenant ci's root · not started")
      expect(page.at_css("#move_held")).to be_nil

      sandbox.update!(power_state: "off")
      post approve_change_request_path(change), params: { second_factor_code: totp_code(totp_secret), plan_hash: change.plan_hash }
      expect(flash[:alert]).to eq("Nothing was approved: sandbox is powered off: start it first, since the move waits for its new address.")
      sandbox.update!(power_state: "on")
      post approve_change_request_path(change), params: { second_factor_code: totp_code(totp_secret), plan_hash: change.plan_hash }
      expect(change.reload.state).to eq("applying")
      expect(Run.where(job_type: "apply").sole.parameters).to eq("root" => "ci", "change_request" => change.id)

      change.update_columns(state: "waiting_for_approval", source_root: "legacy/homealert")
      expect(change.move_refusal).to eq("sandbox is no longer in homealert (Legacy).")
    end

    it "shows the steps live while it applies, and the roots it holds" do
      change = move!(state: "applying", step: "target_applied", merged: true)
      get change_request_path(change)
      dump("move-run-applying")
      expect(page.text.squish).to include("Moving sandbox to ci", "In progress", "Releasing it from fleet (Legacy).", "from tenant fleet (Legacy) Legacy to ci",
                                          "1. Apply tenant ci's root · done", "2. Forget in fleet (Legacy)'s root · running", "3. Move its egress rules · not started",
                                          "Held until it's done: tf-config/tenants/ci, tf-config/projects/fleet, tf-config/projects/network",
                                          "Other changes to fleet (Legacy), ci and the network rules wait until this is done.")
      expect(page.at_css("#resume_move")).to be_nil
      expect(page.css("turbo-cable-stream-source")).to be_present
      expect(page.text).not_to include("Reject")
    end

    it "resumes a failed step with a second factor, and says how to put the VM back by hand after step 2" do
      change = move!(state: "failed", step: "restarted", merged: true)
      get change_request_path(change)
      dump("move-run-failed-step-4")
      expect(page.text.squish).to include("sandbox has no new address", "Needs attention", "terraform exited with status 1", "4. Restart, address, DNS · failed", "✓ Restarted, unless already on its /28",
                                          "· An address in 10.27.192.0/28", "fleet (Legacy) takes no instances back.")
      expect(page.css("form[action='#{revert_change_request_path(change)}'], #abandon_move")).to be_empty
      expect(page.at_css("label[for=resume_code]").text).to eq("Authenticator code or a recovery code")
      expect(page.css("turbo-cable-stream-source")).to be_empty # never refreshes while a code may be being typed
      get run_path(change.apply_run) # the failed step's run names the move's ways on, and links back to them
      expect(page.at_css("#run_change").text.squish).to include("Failed at step 4", "terraform exited with status 1", "Resume, revert or abandon on change ##{change.id} →")

      post resume_change_request_path(change), params: { second_factor_code: "000000" }
      expect(response).to have_http_status(:forbidden)
      post resume_change_request_path(change), params: { second_factor_code: totp_code(totp_secret) }
      expect(flash[:notice]).to eq("Resuming from step 4. The worker re-plans what's left and applies it.")
      expect(change.reload).to have_attributes(state: "applying", failure: nil)
      expect(change.apply_run.parameters).to eq("root" => "ci", "change_request" => change.id, "resume" => "move")
      expect(response).to redirect_to(run_path(change.apply_run)) # its log, live, with the way back to the move
      post resume_change_request_path(change), params: { second_factor_code: totp_code(totp_secret, offset: 1) }
      expect(flash[:notice]).to eq("Only a merged move that stopped can be resumed.")

      { "target_applied" => "Couldn't release sandbox from fleet (Legacy)", "forgotten" => "Couldn't move sandbox's outbound rules", "network_applied" => "Couldn't restart sandbox",
        "addressed" => "Couldn't update sandbox's DNS name", "dns" => "Couldn't move sandbox's services, backups and history" }.each do |step, headline|
        change.update_columns(state: "failed", move_step: step)
        get change_request_path(change)
        expect(page.at_css("h1").text).to eq(headline)
        expect(page.at_css("#resume_move")).to be_present
      end
      allow(Tenants::Roots).to receive(:legacy?).and_return(false)
      get change_request_path(change)
      expect(page.at_css("#move_no_way_back").text).to eq("To put sandbox back, finish this, then move it again.")
    end

    it "reverts a failed step 1 that imported nothing" do
      change = move!(state: "failed", merged: true, target_state: [])
      get change_request_path(change)
      dump("move-run-failed-revert")
      expect(page.text.squish).to include("Couldn't connect sandbox to ci", "sandbox is still in fleet (Legacy). Nothing moved.", "1. Apply tenant ci's root · failed", "Undo the move")
      expect(page.at_css("form[action='#{revert_change_request_path(change)}']")).to be_present

      post revert_change_request_path(change)
      revert = change.revert_change
      expect(response).to redirect_to(run_path(revert.latest_run)) # its propose run, which links back to the revert
      expect(revert).to have_attributes(kind: "revert", state: "proposing", move_change_request: change)
      post revert_change_request_path(change)
      expect(flash[:alert]).to eq("Revert is offered only after a failed step 1 whose target state holds nothing of the instance.")
      get change_request_path(change)
      expect(page.at_css("#move_open_revert").text.squish).to eq("Undoing this move is under way.")
      expect(page.at_css("#resume_code")).to be_nil

      get change_request_path(revert)
      expect(page.text).to include("Undo moving sandbox", "Follows Move sandbox to ci, change ##{change.id}")
      revert.update_columns(state: "applied")
      change.update_columns(state: "superseded")
      RootHold.release!(change)
      get change_request_path(change)
      dump("move-run-reverted")
      expect(page.text.squish).to include("Undone", "sandbox stays in fleet (Legacy).", "Undo moving sandbox, change ##{revert.id}, put everything back.")

      other = move!(state: "failed", merged: false)
      other.update_columns(merge_sha: "c" * 40, move_target_state: [])
      allow_any_instance_of(ChangeRequest).to receive(:revert!).and_raise(ChangeRequest::Held, "held")
      post revert_change_request_path(other)
      expect(flash[:alert]).to eq("Nothing was proposed: held")
    end

    it "abandons a half-done import with a second factor and the VM's name typed" do
      change = move!(state: "failed", merged: true, target_state: [ "module.sandbox.vsphere_virtual_machine.this" ])
      get change_request_path(change)
      dump("move-run-failed-abandon")
      expect(page.at_css("label[for=abandon_code]").text).to eq("Authenticator code or a recovery code")
      expect(page.text.squish).to include("sandbox is recorded in both fleet (Legacy) and ci.", "Or abandon the move", "module.sandbox.vsphere_virtual_machine.this. Abandon removes exactly these.")
      post abandon_change_request_path(change), params: { confirm_name: "nope", second_factor_code: totp_code(totp_secret) }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("#confirm_abandon_name_error").text).to include("Nothing was done: type sandbox exactly to confirm.")
      post abandon_change_request_path(change), params: { confirm_name: "sandbox", second_factor_code: "000000" }
      expect(response).to have_http_status(:forbidden)
      post abandon_change_request_path(change), params: { confirm_name: "sandbox", second_factor_code: totp_code(totp_secret) }
      run = Run.find_by!(job_type: "abandon")
      expect(response).to redirect_to(run_path(run))
      expect(run.parameters).to eq("root" => "ci", "change_request" => change.id)
      get change_request_path(change)
      expect(page.text).to include("Abandoning…")
      post abandon_change_request_path(change), params: { confirm_name: "sandbox", second_factor_code: totp_code(totp_secret, offset: 1) }
      expect(flash[:alert]).to eq("Abandon is offered only after a failed step 1, before a revert.")

      change.update_columns(move_target_state: nil)
      run.update_columns(state: "succeeded")
      get change_request_path(change)
      expect(page.text).to include("sandbox may be recorded in both fleet (Legacy) and ci: that couldn't be read.")
    end

    it "is done: shows where the VM is and its tidy change, approved without a code" do
      change = move!(state: "applied", step: "done", merged: true)
      Instance.where(id: sandbox.id).update_all(tenant: "ci", ipv4: "10.27.192.3")
      get change_request_path(change)
      expect(page.text.squish).to include("Moved sandbox to ci", "Its new address is 10.27.192.3.", "sandbox can't be resized or retired until the move is tidied up.")
      moved = Instance.find(sandbox.id)
      expect(RetireRequest.new(instance: moved).refusal).to eq("sandbox's move (##{change.id}) still has its import and removed files on main: open its tidy change from the move's page and apply it first.")
      expect(ResizeRequest.new(instance: moved).refusal).to eq("sandbox's move (##{change.id}) still has its import and removed files on main: open its tidy change from the move's page and apply it first.")
      post tidy_change_request_path(change)
      tidy = change.tidy_change
      expect(response).to redirect_to(run_path(tidy.latest_run)) # its propose run, which links back to the tidy change
      post tidy_change_request_path(change)
      expect(flash[:alert]).to eq("Only a move that's done and has no tidy change takes one.")

      plan = Run.create!(job_type: "propose", parameters: { "root" => "ci", "change_request" => tidy.id }, root: "ci", state: "succeeded", summary: "ci: No changes. legacy/fleet: No changes.",
                         **Run.starter_columns(operator))
      tidy.update_columns(state: "waiting_for_approval", plan_run_id: plan.id, plan_hash: "e" * 64, head_sha: "b" * 40, pr_number: 242)
      get change_request_path(change)
      dump("move-run-applied")
      expect(page.text.squish).to include("Tidy up after the move needs you. sandbox can't be resized or retired until then.")
      get change_request_path(tidy)
      dump("move-tidy")
      expect(page.text).to include("Tidy up after moving sandbox", "Follows Move sandbox to ci, change ##{change.id}", "ci: No changes. legacy/fleet: No changes.")
      expect(page.at_css("#second_factor_code")).to be_nil
      post approve_change_request_path(tidy), params: { plan_hash: "e" * 64 }
      expect(tidy.reload.state).to eq("applying")

      tidy.update_columns(state: "applied")
      get change_request_path(change)
      expect(page.text.squish).to include("Tidy up after the move is done.")

      allow_any_instance_of(ChangeRequest).to receive(:tidy_due?).and_return(true)
      allow_any_instance_of(ChangeRequest).to receive(:propose_tidy!).and_raise(ChangeRequest::Held, "held")
      post tidy_change_request_path(change)
      expect(flash[:alert]).to eq("Nothing was proposed: held")
    end

    it "lists a stopped move in the bell and on its tenant's Activity tab as one to resume" do
      change = move!(state: "failed", step: "forgotten", merged: true)
      get root_path
      expect(page.css(".bell-item").map(&:text).join).to include("Resume")
      get legacy_tenant_path("fleet", tab: "activity")
      expect(page.text).to include("Failed at step 3: resume")
      expect(change.reject!(actor: operator)).to be(false)
    end
  end
end
