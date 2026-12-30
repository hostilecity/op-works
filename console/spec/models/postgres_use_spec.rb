require "rails_helper"

# Who uses an instance's PostgreSQL (POSTGRES-LISTEN): one change of its services file, with its port and what that opens or closes.
RSpec.describe PostgresUse do
  let(:operator) { create(:operator) }
  let(:catalog) { ServiceCatalog.new(Rails.root.join("..")) }
  let(:had) { { "docker" => {}, "postgres" => { "app_user" => "pay", "app_databases" => [ "pay_production" ], "app_password" => { "secret" => "PAY_DB_PASSWORD" } } } }
  let(:payments) { railed_tenant!("payments", "protected", "private") }
  let(:db) { on_rail!(payments, "db-1", "private") }

  before do
    StoredCatalog.record!(catalog:, commit_sha: "a" * 40)
    ServiceSecret.put!(name: "PAY_DB_PASSWORD", value: "only-for-this-spec", actor: operator)
  end

  def installed!(instance = db, services: had) = InstanceService.create!(tenant: instance.tenant, name: instance.name, state: "generated", services:, commit_sha: "a" * 40, synced_at: 1.day.ago)

  def choose(to, instance: db) = described_class.new(instance: instance.reload, to:)

  def errors(form) = form.tap(&:validate).errors.full_messages

  def ran(job_type, parameters: {}) = Run.create!(job_type:, root: "payments", state: "succeeded", parameters:, **Run.starter_columns(operator))

  def open! = had["postgres"].merge("used_by" => "other_instances")

  it "opens the port to the rail in front, exposes it, and says so, in one change of its services file" do
    installed!
    form = choose("other_instances")
    expect([ form.now?, form.offered?, form.opens ]).to eq([ false, true, "Opens port 5432 to payments' protected instances, and to db-1's own rail." ])
    change = form.submit!(actor: operator)
    expect(form.errors).to be_empty
    expect(change).to have_attributes(kind: "services", title: "Let other instances use PostgreSQL on db-1 in payments", recorded_paths: [ "tf-config/tenants/payments/instance_db-1.services.yml", "tf-config/projects/network/access_tenant_payments.tf" ])
    expect(change.files.first.dig("services", "services", "postgres")).to eq(open!)
    opening = change.files.last.dig("tenant_access", "state", "openings").sole
    expect(opening).to include("from" => "payments/protected", "vm" => "db-1", "port" => "postgres")
    expect(change.reach).to eq("use" => "other_instances", "rules" => [ { "id" => opening["id"], "opening" => true, "tenant" => "payments", "from" => "payments/protected", "to" => "db-1", "vm" => "db-1", "port" => "postgres", "ports" => [ "5432" ], "protocol" => "TCP" } ],
                               "port" => { "operation" => "expose", "instance" => db.id, "vm" => "db-1", "name" => "postgres", "ports" => [ "5432" ], "protocol" => "TCP", "front" => "payments/protected" })
    expect(db.port_exposures).to be_empty # once it is applied
    expect(TenantAccessRequest.new(tenant: payments).refusal).to include("Change ##{change.id}")
    expect(ChangeTitle.new(change)).to have_attributes(now: "Let other instances use PostgreSQL on db-1", doing: "Letting other instances use PostgreSQL on db-1")
    expect(described_class.stale(change)).to be_nil
    expect(errors(choose("other_instances"))).to eq([ "Change ##{change.id} for db-1's services is still open." ])
  end

  it "opens nothing where no rail is in front, and still exposes the port" do
    one = on_rail!(railed_tenant!("shop", "protected"), "db-2", "protected")
    public_rail = on_rail!(railed_tenant!("web", "public", "protected"), "db-3", "public")
    { one => "Opens port 5432 to the other instances in shop.", public_rail => "Opens port 5432 to db-3's own rail." }.each do |instance, words|
      installed!(instance)
      form = choose("other_instances", instance:)
      expect(form.opens).to eq(words)
      expect(form.submit!(actor: operator)).to have_attributes(files: [ include("services") ], reach: { "use" => "other_instances", "rules" => [], "port" => include("operation" => "expose", "name" => "postgres").and(satisfy { !_1.key?("front") }) }, opens_reach?: false)
    end
    front = on_rail!(Tenant.find_by!(key: "web"), "db-4", "protected")
    expect(choose("other_instances", instance: front).opens).to eq("Opens port 5432 to web's public instances, and to db-4's own rail.")
  end

  it "uses a port that is exposed already as it is" do
    installed!
    db.port_exposures.create!(name: "db", ports: [ "5432" ], protocol: "TCP")
    rules_on_main!(payments, vms: { "db-1" => { "host" => "db-1.example.net", "rail" => "payments/private", "ports" => { "db" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } }, openings: [ { "id" => "o00000a", "from" => "payments/protected", "vm" => "db-1", "port" => "db" } ])
    change = choose("other_instances").submit!(actor: operator)
    expect([ change.files.size, change.reach["rules"], change.reach["port"]["name"] ]).to eq([ 1, [], "db" ])
  end

  it "closes it again: the opening, the file that had only that, then the port" do
    installed!(services: had.merge("postgres" => open!))
    port = db.port_exposures.create!(name: "postgres", ports: [ "5432" ], protocol: "TCP")
    vms = { "db-1" => { "host" => "db-1.example.net", "rail" => "payments/private", "ports" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } }
    rules_on_main!(payments, vms:, openings: [ { "id" => "o00000a", "from" => "payments/protected", "vm" => "db-1", "port" => "postgres" } ])
    kept = ChangeRequest.new(root: "payments", kind: "services", files: [ { "services" => { "name" => "db-1", "services" => had } }, { "delete" => "tf-config/projects/network/access_tenant_payments.tf" } ])
    expect(kept.tap(&:validate).errors[:files]).to include("can delete only payments's instance files") # none but a change that closes its port
    expect(ExposeRequest.new(instance: db, operation: "remove", params: { name: "postgres" }).tap(&:validate).errors.full_messages).to eq([ "Apps on other instances use PostgreSQL through it. Change that on its PostgreSQL tab." ])
    form = choose("")
    expect(form.now?).to be(true)
    change = form.submit!(actor: operator)
    expect(change.files.first.dig("services", "services", "postgres")).to eq(had["postgres"])
    expect(change.files.last).to eq("delete" => "tf-config/projects/network/access_tenant_payments.tf")
    expect(change).to have_attributes(title: "Stop other instances using PostgreSQL on db-1 in payments", closes_reach?: true, opens_reach?: true, tenant_access_entries: { "payments" => nil })
    expect(change.reach["rules"].sole).to include("id" => "o00000a")
    expect(ChangeRequest.pending_tenant_access("payments")).to eq(change)
    written = change.dup.tap { _1.files = [ change.files.first, { "tenant_access" => { "tenant" => "payments", "state" => ChangeRequest.tenant_access_state("payments") } } ] }
    expect(written.tap(&:validate).errors[:reach]).to eq([ "must be the rules its files add" ]) # it says that it goes, and its file keeps it
    change.reload.update_columns(state: "applied", merge_sha: "e" * 40, merged_at: Time.current)
    expect(ChangeRequest.tenant_access_state("payments")).to be_nil
    expect(port.reload).to be_present # the worker's to take
  end

  it "leaves a port of more than PostgreSQL's open when it closes" do
    installed!(services: had.merge("postgres" => open!))
    db.port_exposures.create!(name: "all", ports: [ "5000:6000" ], protocol: "TCP")
    expect(choose("").submit!(actor: operator)).to have_attributes(reach: { "use" => "own", "rules" => [] }, files: [ include("services") ])
  end

  it "stays open while another tenant's rule uses its port, and says which" do
    installed!(services: had.merge("postgres" => open!))
    new_tenant!("lab")
    db.port_exposures.create!(name: "postgres", ports: [ "5432" ], protocol: "TCP")
    vms = { "db-1" => { "host" => "db-1.example.net", "rail" => "payments/private", "ports" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } }
    rules_on_main!(payments, vms:, rules: [ { "id" => "r00000a", "from" => "tenant", "source" => "lab", "targets" => [ { "id" => "t00000a", "vm" => "db-1", "port" => "postgres" } ] } ])
    expect(errors(choose(""))).to eq([ "Tenant lab's rule uses its port. Remove it there first." ])
    db.port_exposures.first.update!(name: "all", ports: [ "5000:6000" ]) # and one through a range, which has other users than its name says
    rules_on_main!(payments, vms: { "db-1" => vms["db-1"].merge("ports" => { "all" => { "ports" => [ "5000:6000" ], "protocol" => "TCP" } }) }, rules: [ { "id" => "r00000b", "from" => "tenant", "source" => "lab", "targets" => [ { "id" => "t00000b", "vm" => "db-1", "port" => "all" } ] } ])
    expect(errors(choose(""))).to eq([ "Tenant lab's rule uses its port. Remove it there first." ])
    expect(ExposeRequest.new(instance: db.reload, operation: "remove", params: { name: "all" }).tap(&:validate).errors.full_messages.first).to include("uses this port")
  end

  it "says when what it lists isn't so any more" do
    installed!
    change = choose("other_instances").submit!(actor: operator)
    change.reach["port"]["front"] = nil
    expect(described_class.stale(change)).to eq("the rails of payments changed since this was planned")
    expect(described_class.stale(ChangeRequest.new)).to be_nil
    allow_any_instance_of(described_class).to receive(:rules).and_return([ { "from" => "tenant", "source" => "lab" } ])
    change.reach["use"] = "own" # which closes whatever is open, so the rails say nothing of it
    expect(described_class.stale(change)).to eq("tenant lab's rule uses its port")
    db.update!(removed_at: Time.current)
    expect(described_class.stale(change)).to eq("db-1 is gone")
  end

  # The review of #745: main had the setting, and the next change of anything opened the port without a word.
  describe "once it is merged" do
    def merged!(change, **more) = change.update_columns(state: "failed", failure: "It stopped", merge_sha: "e" * 40, merged_at: Time.current, approved_at: Time.current, **more)

    it "can't be rejected, whether it opened a rule or not, and holds the instance's other changes" do
      installed!
      change = choose("other_instances").submit!(actor: operator)
      expect(change.merged_reject_refusal).to be_nil
      merged!(change)
      [ change.reach, change.reach.merge("opened_at" => "x"), change.reach.merge("rules" => []) ].each do |reach|
        change.update_columns(reach:)
        expect([ change.merged_reject_refusal, change.reject!(actor: operator), change.reload.state ]).to eq([ "It has started, so it can't be rejected.", false, "failed" ])
      end
      expect(ServicesRequest.edit(instance: db, service: "postgres", inputs: { "postgres" => { "app_user" => "pay", "app_databases" => "pay_production, more", "app_password" => "PAY_DB_PASSWORD" } }).refusal).to include("Change ##{change.id}")
    end

    it "is ended by taking it back, which takes its place and its rule out, though main's services weren't read since" do
      installed!
      change = choose("other_instances").submit!(actor: operator)
      merged!(change)
      expect(choose("other_instances").refusal).to include("Change ##{change.id}")
      form = choose("")
      expect([ form.ending, form.refusal, form.now? ]).to eq([ change, nil, true ])
      back = form.submit!(actor: operator)
      expect(form.errors.full_messages).to be_empty
      expect(back).to have_attributes(use: "own", closes_reach?: true, tenant_access_entries: { "payments" => nil })
      expect(back.reach["rules"].pluck("id")).to eq(change.reach["rules"].pluck("id"))
      expect(change.reload).to have_attributes(state: "superseded", superseded_by: back)
      back.update_columns(state: "rejected")
      %w[proposing applying].each do |running| # not while it is at work
        change.update_columns(state: running, superseded_by_id: nil, approved_plan_hash: "a" * 64, approved_head_sha: "b" * 40, approved_at: Time.current, approved_by_label: "jane@example.com")
        expect([ choose("").refusal, choose("").submit!(actor: operator) ]).to match([ include("Change ##{change.id}"), nil ])
      end
    end

    # Every way a change ends, for the opening and for what takes it back: main isn't left saying that others use it with neither open.
    describe "and taken back" do
      let(:change) { choose("other_instances").submit!(actor: operator).tap { merged!(_1, apply_run_id: opening_run.id) } }
      let(:opening_run) { ran("service_apply") }
      let(:back) { choose("").submit!(actor: operator) }

      before { installed!; change; back }

      def open_ones = ChangeRequest.pending.where(target_path: change.target_path).to_a

      def given_back = have_attributes(state: "failed", superseded_by: nil, failure: "It stopped.", merged_reject_refusal: be_present, plan_again?: true)

      it "is open again once that is rejected" do
        back.update_columns(state: "waiting_for_approval")
        expect(back.reject!(actor: operator)).to be(true)
        expect(change.reload).to given_back
        expect(open_ones).to eq([ change ])
      end

      it "is open again once that fails, before its pull request, for good, or for something outside it" do
        [ {}, { final: true }, { replan: true } ].each do |how|
          back.update_columns(pr_number: 90, replan_head_sha: ("b" * 40 if how[:replan]))
          expect(back.failed!(from: "proposing", message: "The push failed", final: how[:final] || false)).to be(true)
          expect(change.reload).to given_back
          expect(open_ones).to eq([ change ])
          change.superseded!(by: back, actor: operator)
          back.update_columns(state: "proposing")
        end
      end

      it "is taken back again when that is tried again, but not while it is at work itself" do
        back.update_columns(pr_number: 90, replan_head_sha: "b" * 40)
        back.failed!(from: "proposing", message: "GitHub didn't answer")
        change.reload.update_columns(state: "proposing")
        expect(back.reload.plan_again!(actor: operator)).to be(false)
        change.update_columns(state: "failed")
        expect(back.plan_again!(actor: operator)).to be(true)
        expect(change.reload).to have_attributes(state: "superseded", superseded_by: back)
        expect(open_ones).to eq([ back ])
      end

      it "is taken back by another, once that failed" do
        back.failed!(from: "proposing", message: "The push failed", final: true)
        again = choose("").submit!(actor: operator)
        expect([ again.takes_back, change.reload.superseded_by, open_ones ]).to eq([ change, again, [ again ] ])
      end

      it "stays taken back once that is merged, which is then what is open" do
        merged!(back)
        back.update_columns(state: "applying", approved_plan_hash: "a" * 64, approved_head_sha: "b" * 40, approved_by_label: "jane@example.com")
        back.failed!(from: "applying", message: "Ansible stopped")
        expect([ change.reload.state, open_ones, back.reload.reject!(actor: operator) ]).to eq([ "superseded", [ back ], false ])
      end

      it "leaves neither open for no moment: that doesn't end when this can't be given back" do
        allow_any_instance_of(ChangeRequest).to receive(:reopen_taken_back!).and_raise(ActiveRecord::StatementInvalid)
        expect { back.failed!(from: "proposing", message: "x") }.to raise_error(ActiveRecord::StatementInvalid)
        expect([ back.reload.state, change.reload.state ]).to eq(%w[proposing superseded])
      end

      it "says that a port is still exposed, where no rail is in front" do
        back.failed!(from: "proposing", message: "x")
        change.reload.update_columns(reach: change.reach.merge("rules" => []), files: change.files.first(1))
        db.port_exposures.create!(name: "postgres", ports: [ "5432" ], protocol: "TCP")
        change.reload.end_off_main!(actor: operator, rules_off: false)
        expect(change.failure).to eq("Main no longer has it, so it ended. db-1 still exposes 5432: stop exposing it on its Overview.")
      end

      it "doesn't close a port that was exposed since it was planned" do
        expect(described_class.stale(back)).to be_nil
        db.port_exposures.create!(name: "postgres", ports: [ "5432" ], protocol: "TCP")
        expect(described_class.stale(back)).to eq("its port was exposed since this was planned")
      end
    end

    it "is said by any other change whose play would open or close the port" do
      installed!(services: had.merge("postgres" => open!))
      facts = lambda do |before, after|
        change = ChangeRequest.new(root: "payments", kind: "services", title: "Databases", files: [ { "services" => { "name" => "db-1", "services" => after } } ]).tap(&:validate)
        found = Runs::ChangeSummary::ServiceRules::Facts.new(before:, after:, catalog:, recaps: [])
        Runs::ChangeSummary.for(change, nil, services: found)["rows"].map { [ _1["label"], _1["value"] ] }
      end
      more = ->(services) { services.merge("postgres" => services["postgres"].merge("app_databases" => %w[pay_production more])) }
      opened = had.merge("postgres" => open!)
      made = ->(services, **values) { ChangeRequest.create!(root: "payments", kind: "services", title: "Applied", state: "applied", merge_sha: "f" * 40, merged_at: Time.current, apply_run: ran("service_apply"), files: [ { "services" => { "name" => "db-1", "services" => services } } ], **ChangeRequest.requested_by(operator), **values) }
      applied = ->(services) { made.(services) }
      rules_on_main!(payments, vms: { "db-1" => { "host" => "db-1.example.net", "rail" => "payments/private", "ports" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } } } }, openings: [ { "id" => "o00000a", "from" => "payments/protected", "vm" => "db-1", "port" => "postgres" } ])
      quiet = [ [ "PostgreSQL: Databases", "pay_production, more" ] ]
      opens = [ [ "PostgreSQL", "Apps on other instances can use it" ], [ "Can reach it", "payments' protected rail" ], [ "Also", "db-1's own rail" ], [ "Restarts", "PostgreSQL on db-1" ] ]
      expect(facts.(opened, more.(opened))).to eq([ *quiet, *opens ]) # nothing is known of what was applied
      expect(facts.(had, more.(had))).to eq(quiet) # its own instance's alone is the default
      applied.(had)
      expect(facts.(opened, more.(opened))).to eq([ *quiet, *opens ])
      expect(facts.(opened, opened)).to eq(opens) # Check and approve, of main as it is
      applied.(opened)
      expect(facts.(opened, more.(opened)).size).to eq(1)
      expect(facts.(had, more.(had))).to eq([ [ "PostgreSQL: Databases", "pay_production, more" ], [ "PostgreSQL", "Only apps on db-1 can use it" ], [ "Restarts", "PostgreSQL on db-1" ] ])
      expect(facts.(had, had.except("postgres")).map(&:first)).to eq([ "Service" ])
      made.(opened, merge_sha: nil, merged_at: nil) # Check and approve, which merges nothing
      applied.(had)
      expect(facts.(had, more.(had))).to eq(quiet)
      expect(facts.(opened, opened)).to eq(opens)
      # an opening that began and was changed back on GitHub: nobody knows how far it got
      made.(opened, state: "superseded", reach: { "use" => "other_instances", "rules" => [] })
      expect(facts.(had, more.(had)).size).to eq(3)
      applied.(had)
      expect(facts.(had, more.(had))).to eq(quiet)
    end

    it "reads what an instance came with, once that is installed, and nothing of an earlier one of its name" do
      db
      opened = had.merge("postgres" => open!)
      made = ->(kind, files) { ChangeRequest.create!(root: "payments", kind:, title: "Made", files:, state: "applied", merge_sha: "f" * 40, merged_at: Time.current, apply_run: ran("apply"), **ChangeRequest.requested_by(operator)).tap { |change| change.update_columns(target_path: Generated::Writer.path_for("payments", "db-1")) if kind != "services" } }
      made.("services", [ { "services" => { "name" => "db-1", "services" => opened } } ])
      expect([ described_class.unsaid?("payments", "db-1", opened), described_class.unsaid?("payments", "db-1", had) ]).to eq([ false, true ])
      retired = made.("services", [ { "services" => { "name" => "db-1", "services" => {} } } ])
      retired.update_columns(kind: "retire", target_path: Generated::Writer.path_for("payments", "db-1"))
      expect([ described_class.unsaid?("payments", "db-1", opened), described_class.unsaid?("payments", "db-1", had) ]).to eq([ true, false ])
      request = made.("services", [ { "services" => { "name" => "db-1", "services" => opened } } ])
      request.update_columns(kind: "request", target_path: Generated::Writer.path_for("payments", "db-1"))
      expect(described_class.unsaid?("payments", "db-1", opened)).to be(true) # not installed
      ran("service_install", parameters: { "tenant" => "payments", "change_request" => request.id })
      expect([ described_class.unsaid?("payments", "db-1", opened), described_class.unsaid?("payments", "db-1", had) ]).to eq([ false, true ])
      expect(described_class.unsaid?("payments", "gone", opened)).to be(true)
    end
  end

  it "is never offered on the console's own instance or a legacy tenant's, nor opened where it can't be" do
    console = on_rail!(railed_tenant!("op-works", "protected"), "console", "protected")
    console_vm_in!("op-works")
    installed!(console)
    expect([ choose("other_instances", instance: console).offered?, errors(choose("other_instances", instance: console)) ]).to eq([ false, [ "Only apps on console can use its PostgreSQL." ] ])
    legacy = Instance.create!(tenant: "legacy/fleet", name: "old", address: "module.old", in_git: true, in_state: true, dns_name: "old.example.net")
    installed!(legacy)
    expect(errors(choose("other_instances", instance: legacy))).to eq([ "Only apps on old can use its PostgreSQL." ])
    expect(errors(choose("other_instances"))).to eq([ "PostgreSQL isn't on db-1." ])
    recorded = installed!(services: had.merge("postgres" => had["postgres"].merge("app_user" => "postgres")))
    expect(errors(choose("other_instances"))).to eq([ "Its application user is PostgreSQL's superuser, which can't connect from other instances." ])
    recorded.update!(services: had)
    db.port_exposures.create!(name: "postgres", ports: [ "5433" ], protocol: "TCP")
    expect(errors(choose("other_instances"))).to eq([ "db-1 exposes something else as postgres. Give that another name first." ])
    db.port_exposures.destroy_all
    db.update!(dns_name: nil)
    expect(errors(choose("other_instances"))).to eq([ "db-1 has no DNS record yet: choose this once it has one." ])
    db.update!(dns_name: "db-1.example.net")
    expect(errors(choose(""))).to eq([]) # its services change says that nothing changes
    expect(choose("").tap { |form| form.submit!(actor: operator) }.errors.full_messages).to eq([ "These are the services main has already: nothing to change." ])
  end

  it "leaves an opening of an app put online between its rails to be said as that" do
    rule = { "id" => "o00000a", "opening" => true, "tenant" => "payments", "from" => "payments/protected", "to" => "db-1", "vm" => "db-1", "port" => "https", "ports" => [ "443" ], "protocol" => "TCP" }
    change = ChangeRequest.new(kind: "services", root: payments.key, reach: { "rules" => [ rule ] })
    expect(change.use_openings).to eq([])
    expect(ApplicationController.helpers.reach_lines(change).size).to eq(1)
  end

  it "says why its rules can't be written, found under the lock" do
    installed!
    form = choose("other_instances")
    allow_any_instance_of(TenantAccessRequest).to receive(:opening).and_raise(ArgumentError, "the file moved on")
    expect([ form.submit!(actor: operator), form.errors.full_messages, ChangeRequest.where(kind: "services").count ]).to eq([ nil, [ "The file moved on." ], 0 ])
  end
end
