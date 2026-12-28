require "rails_helper"

# Deleting an emptied legacy tenant (LEGACY-TENANT-DELETE, FR-6.7, ADR 0023 point 3; mockup tenant-legacy.html, the
# Delete card): the card refused with its reason and ready once the tenant is empty, Delete and Check again, the change
# it opens, its approval checked again, and the tenant once deleted: hidden from Tenants, with a short page of its own.
RSpec.describe "Deleting a legacy tenant", :signed_in, type: :request do
  let!(:totp_secret) { enrol_second_factor(operator).first }
  let(:tenant) { Tenant.find_by!(key: "legacy/fleet") }
  let(:check_run) { Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "succeeded", summary: "No changes.", **Run.starter_columns(Audit::SYSTEM)) }

  before { state_bucket!(actor: operator) }

  def page = Nokogiri::HTML(response.body)

  def card = page.at_css("section#delete")

  def facts = page.css(".kv dt").to_h { [ _1.text, _1.next_element.text.squish ] }

  def dump(name)
    return unless ENV["LTD_DUMPS"]

    FileUtils.mkdir_p(ENV["LTD_DUMPS"])
    File.write(File.join(ENV["LTD_DUMPS"], "#{name}.html"), response.body)
  end

  def vm(name, tenant: "legacy/fleet", network: "public")
    Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, power_state: "on", num_cpus: 1, memory_mb: 2048, disk_gb: 20,
                     network:, dns_name: "#{name}-vm.hostilecity.net", observed_at: 1.hour.ago)
  end

  # As a worker plan of an empty root leaves it.
  def emptied!
    tenant.update!(root_resources: 0, root_checked_at: Time.utc(2026, 12, 14, 15, 10), root_check_run: check_run, root_files: %w[backend.tf providers.tf variables.tf],
                   root_port_groups: [])
  end

  def confirm(name = "fleet") = { ConfirmsName::PARAM => name }

  describe "the card" do
    it "is refused with its reason while VMs remain, a move out among them, and offers Check again" do
      vm("fleet")
      vm("sandbox")
      move = ChangeRequest.new(root: "fleet", source_root: "legacy/fleet", kind: "move", title: "Move sandbox into fleet", state: "applying", files: [ {} ],
                               target_path: "tf-config/tenants/fleet/instance_sandbox.tf", approved_plan_hash: "f" * 64, merge_sha: "c" * 40, merged_at: Time.current,
                               **ChangeRequest.requested_by(operator)).tap { _1.save!(validate: false) }
      emptied!
      get legacy_tenant_path("fleet", tab: "settings")
      dump("legacy-delete-refused")
      expect(card.at_css("h2").text).to eq("Delete legacy tenant fleet")
      expect(card.text.squish).to include("Opens a change that deletes the whole folder tf-config/projects/fleet/ (backend.tf, providers.tf, variables.tf), hand-written files included.",
                                          "The empty state object projects/fleet/default.tfstate stays in the bucket for you to delete by hand if you want: the console never deletes state.",
                                          "Last read by plan ##{check_run.id}, 14 Dec 15:10 UTC.")
      expect(card.at_css("#legacy_delete_refused").text.squish).to eq("Can't delete now. fleet (Legacy) still has fleet, and sandbox's move (##{move.id}) isn't done: move or retire them first.")
      button = card.at_css("button[aria-disabled=true]")
      expect([ button.text, button["aria-describedby"] ]).to eq([ "Delete fleet (Legacy)", "legacy_delete_refused" ])
      expect(card.at_css("form[action='#{check_legacy_tenant_path('fleet')}'] button").text).to eq("Check again")
      expect(card.at_css("form[action='#{delete_legacy_tenant_path('fleet')}']")).to be_nil
    end

    it "says while its root is being read, or hasn't been yet" do
      get legacy_tenant_path("homealert", tab: "settings")
      expect(card.at_css("#legacy_delete_check").text.squish).to eq("Not read yet. Check again")
      running = Run.create!(job_type: "plan", parameters: { "root" => "legacy/homealert" }, root: "legacy/homealert", state: "running", **Run.starter_columns(Audit::SYSTEM))
      get legacy_tenant_path("homealert", tab: "settings")
      expect(card.at_css("#legacy_delete_check").text.squish).to eq("Reading its root now: plan ##{running.id}. Checking…")
      expect(card.at_css("turbo-cable-stream-source")["signed-stream-name"]).to eq(Turbo::StreamsChannel.signed_stream_name([ running, :state ])) # and follows it
      expect { running.finish!("succeeded") }.to have_broadcasted_to(Turbo::StreamsChannel.signed_stream_name([ running, :state ]).then { Turbo::StreamsChannel.verified_stream_name(_1) }).with(a_string_including('target="legacy_delete_refused_frame"'))
    end

    it "is ready once the tenant is empty: what was checked, and its name typed to confirm" do
      emptied!
      get legacy_tenant_path("fleet", tab: "settings")
      dump("legacy-delete-ready")
      expect(card.css("#legacy_delete_ready li").map { _1.text.squish }).to eq([ "No instances, and no change open on its root",
                                                                                 "Its state holds no managed resource: read by plan ##{check_run.id}, 14 Dec 15:10 UTC Check again",
                                                                                 "Its last plan shows no changes" ])
      form = card.at_css("form[action='#{delete_legacy_tenant_path('fleet')}']")
      expect(form.at_css("label").text.squish).to eq("Type fleet to confirm")
      expect(form.at_css("button[type=submit]").text).to eq("Delete fleet (Legacy)")
      expect(card.at_css("#legacy_delete_check")).to be_nil # the list says it
      running = Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", state: "queued", **Run.starter_columns(Audit::SYSTEM))
      get legacy_tenant_path("fleet", tab: "settings")
      expect(card.at_css("#legacy_delete_ready").text.squish).not_to include("Check again")
      expect(card.at_css("#legacy_delete_check").text.squish).to eq("Reading its root now: plan ##{running.id}. Checking…")
    end
  end

  describe "Delete" do
    before { emptied! }

    it "refuses an unconfirmed name or a refused deletion on the page, and opens the change once confirmed" do
      post delete_legacy_tenant_path("fleet"), params: confirm("flee")
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("#confirm_legacy_tenant_name_error").text.squish).to eq("Nothing was done: type fleet exactly to confirm.")
      expect(flash[:alert]).to start_with("Nothing was done, as it wasn&#39;t confirmed: ")

      allow_any_instance_of(LegacyTenantDeletion).to receive(:valid?).and_wrap_original do |original|
        vm("late") # a VM recorded between the page and the lock
        original.call
      end
      post delete_legacy_tenant_path("fleet"), params: confirm
      expect(response).to have_http_status(:unprocessable_content)
      expect(flash[:alert]).to include("Nothing was done, as it was refused")
      expect(card.at_css("#legacy_delete_refused").text.squish).to eq("Can't delete now. fleet (Legacy) still has late: move or retire it first.")
      expect(ChangeRequest.where(kind: "tenant_root")).to be_empty
      allow_any_instance_of(LegacyTenantDeletion).to receive(:valid?).and_call_original
      Instance.delete_all

      post delete_legacy_tenant_path("fleet"), params: confirm
      change = ChangeRequest.find_by!(kind: "tenant_root")
      expect(response).to redirect_to(change_request_path(change))
      expect(flash[:notice]).to eq("Deleting fleet (Legacy). It needs your approval once it is ready.")
      get legacy_tenant_path("fleet", tab: "settings")
      expect(card.at_css("#legacy_delete_pending").text.squish).to eq("Deleting Change ##{change.id} (proposing) deletes it once you approve it.")
    end

    it "is for a current legacy tenant only" do
      post delete_legacy_tenant_path("web"), params: confirm("web")
      expect(response).to redirect_to(tenants_path)
      expect(flash[:alert]).to eq("There is no current legacy tenant web: it was deleted, or never was one.")
    end
  end

  it "Check again starts a plan of its root, once" do
    post check_legacy_tenant_path("fleet")
    run = Run.find_by!(job_type: "plan", root: "legacy/fleet")
    expect(response).to redirect_to(legacy_tenant_path("fleet", tab: "settings", anchor: "delete"))
    expect(run.state).to eq("queued")
    expect { post check_legacy_tenant_path("fleet") }.not_to change(Run, :count)
  end

  describe "the change" do
    before { emptied! }

    def deletion!
      change = LegacyTenantDeletion.new(tenant:).submit!(actor: operator)
      plan = Runs::TerraformPlan.new({ "resource_changes" => [] })
      plan_run = Run.create!(job_type: "propose", parameters: { "root" => "legacy/fleet", "change_request" => change.id }, root: "legacy/fleet", state: "succeeded",
                             summary: "No changes.", **Run.starter_columns(operator))
      Run.where(job_type: "propose", state: "queued").update_all(state: "succeeded")
      tenant.update!(root_check_run: plan_run)
      change.update!(pr_number: 42)
      change.waiting_on!(plan_run:, plan:, head_sha: "b" * 40, base_sha: "a" * 40)
      change
    end

    it "shows the plan of main before the deletion and the whole folder, and checks the deletion again at approval" do
      change = deletion!
      get change_request_path(change)
      dump("legacy-delete-change")
      text = page.text.squish
      expect(text).to include("tenant fleet (Legacy)", "Delete tenant fleet (Legacy)", "No changes.",
                              "Terraform's plan, read only, of tf-config/projects/fleet on main before the deletion: the folder can't be planned once it's gone.",
                              "aaaaaaa on main, the pull request's parent",
                              "tf-config/projects/fleet/ deleted, the whole folder",
                              "Hand-written files included: backend.tf, providers.tf, variables.tf")

      vm("late")
      post approve_change_request_path(change), params: { second_factor_code: totp_code(totp_secret), plan_hash: change.plan_hash }
      expect(flash[:alert]).to eq("Nothing was approved: fleet (Legacy) still has late: move or retire it first.")
      expect(change.reload.state).to eq("waiting_for_approval")
      get change_request_path(change) # the reason stays on the page, with Reject alone
      expect(page.at_css("#change_notice .now").text).to eq("fleet (Legacy) still has late: move or retire it first.")
      expect(page.at_css("#approve_change")).to be_nil
      expect(page.at_css("#reject_change")).to be_present
      Instance.delete_all
      post approve_change_request_path(change), params: { second_factor_code: totp_code(totp_secret, offset: 1), plan_hash: change.plan_hash }
      expect(change.reload.state).to eq("applying")
      expect(Run.where(job_type: "apply").sole.parameters).to eq("root" => "legacy/fleet", "change_request" => change.id)
    end

    it "keeps a deleted tenant's change, runs and history named, and its page short" do
      allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(deleted_legacy_tenants: []))
      change = deletion!
      change.update_columns(state: "applied", merge_sha: "c" * 40, merged_at: Time.current)
      tenant.legacy_deleted!(change)

      get tenants_path
      dump("legacy-delete-tenants-after")
      names = page.css(".tl .who strong").map { _1.text.squish }
      expect(names).not_to include("fleet (Legacy) Legacy")
      expect(page.at_css("a[href='#{tenants_path(deleted: 1, anchor: 'deleted_heading')}']").text).to eq("Show deleted (1)")
      expect(page.at_css("#deleted_heading")).to be_nil

      get tenants_path(deleted: 1)
      dump("legacy-delete-tenants-deleted")
      deleted = page.at_css("section[aria-labelledby=deleted_heading]")
      expect(deleted.css("li").map { _1.text.squish }).to eq([ "fleet (Legacy) Legacy · deleted #{tenant.reload.deleted_at.utc.strftime('%-d %b %H:%M UTC')} by change ##{change.id}" ])
      expect(deleted.at_css("a[href='#{legacy_tenant_path('fleet')}']")).to be_present

      get legacy_tenant_path("fleet")
      dump("legacy-delete-deleted-page")
      expect(response).to have_http_status(:ok)
      expect(page.text.squish).to include("fleet (Legacy) is deleted", "You may delete it by hand.", "they're in Activity, its changes under Changes and its runs under Checks and backups, unfiltered, since its Tenant filter lists current tenants only.")
      expect(page.at_css("main a[href='/activity/other?show=every']")).to be_present
      expect(page.at_css("a[href='#{activity_path}']")).to be_present
      expect(page.at_css("#deleted_config_step").text.squish).to eq("One step left for you: add fleet to deleted_legacy_tenants in console/config/console.yml in a pull request, " \
                                                                    "so a console database made from scratch never seeds it again.")
      expect(facts).to eq("Deleted" => tenant.deleted_at.utc.strftime("%-d %b %H:%M UTC"), "By" => "Change ##{change.id}, Delete legacy tenant fleet and its root",
                          "Terraform root" => "tf-config/projects/fleet/ (gone from main)", "State" => "gs://tf-state-example/projects/fleet/default.tfstate")
      change.update_columns(state: "waiting_for_approval")
      get change_request_path(change)
      expect(page.text.squish).to include("Delete tenant fleet (Legacy)")
      post approve_change_request_path(change), params: { second_factor_code: totp_code(totp_secret), plan_hash: change.plan_hash }
      expect(flash[:alert]).to eq("Nothing was approved: fleet (Legacy) is deleted already.")

      allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(deleted_legacy_tenants: %w[fleet]))
      get legacy_tenant_path("fleet")
      expect(page.at_css("#deleted_config_step")).to be_nil
      tenant.update_columns(delete_change_request_id: nil)
      Integration.for("state_bucket").update_columns(settings: {})
      get legacy_tenant_path("fleet")
      expect(facts.values_at("By", "State")).to eq([ "A change no longer recorded", "projects/fleet/default.tfstate" ])
      expect(ChangeRequest.new(kind: "tenant_root", root: "legacy/gone").root_deletion_refusal).to eq("Tenant gone (Legacy) is gone.")
      expect(ChangeRequest.new(kind: "retire", root: "legacy/fleet").root_deletion_refusal).to be_nil
    end

    it "lists no deleted tenant when none is" do
      get tenants_path(deleted: 1)
      expect(page.at_css("section[aria-labelledby=deleted_heading]").text.squish).to include("None: no legacy tenant has been deleted.", "Hide deleted")
    end
  end
end
