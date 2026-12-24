require "rails_helper"

# The audit log page (P1-AUDIT, FR-S.4; NEW-LOOK, mockup audit.html): read-only, filterable, bookmarkable, paged by keyset.
RSpec.describe "The audit log", :signed_in, type: :request do
  def page = Nokogiri::HTML(response.body)

  # The log at this query; built as a query string, since URL helpers drop a parameter called action.
  def log_path(**query) = query.empty? ? audit_log_path : "#{audit_log_path}?#{query.to_query}"

  # Only what each example adds: signing in already recorded the operator being allowed and signing in.
  before { delete_committed_audit_events }

  # [when, who, action, target, details].
  def rows = page.css(".c-au").map { |row| [ ".tm", ".an", "strong", ".tg", ".dt" ].map { row.at_css(_1).text.squish } }

  def add(action, actor: Audit::SYSTEM, label: "x@example.com", changes: {}, secrets: [], at: nil)
    event = AuditEvent.transaction { Audit.record(actor:, action:, target_label: label, changes:, secrets:) }
    event.class.connection.execute("SET session_replication_role = replica") if at
    AuditEvent.where(id: event.id).update_all(occurred_at: at) if at
    event
  ensure
    event&.class&.connection&.execute("SET session_replication_role = origin") if at
  end

  it "lists the newest first under Activity, with who, action, target and details, secrets by name only" do
    add(Audit::Actions::OPERATOR_ALLOWED, label: "alex@example.com", changes: { "email" => [ nil, "alex@example.com" ] }, at: 1.hour.ago)
    add(Audit::Actions::OPERATOR_SIGNED_IN, actor: operator, label: "operator@example.com", changes: { "url" => [ "a", "b" ] }, secrets: [ "api_token" ])
    get audit_log_path
    expect(response).to have_http_status(:ok)
    expect(page.at_css("h1").text).to eq("Activity")
    expect(page.at_css("nav[aria-label=Activity] a[aria-current=page]").text).to eq("Audit log")
    expect(page.at_css("nav[aria-label=Main] a[aria-current=page]").text.strip).to eq("Activity")
    expect(rows.map { |r| r[1..4] }).to eq([
      [ "operator@example.com", "Signed in", "operator@example.com", "url: a → b · secrets changed: api_token" ],
      [ "system", "Operator allowed", "alex@example.com", "email: — → alex@example.com" ]
    ])
    expect(page.at_css(".c-au time")["datetime"]).to match(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/)
  end

  it "shows a plain project in an entry from before the rename as its legacy tenant, tagged, changing nothing recorded (TENANT-RENAME)" do
    add(Audit::Actions::RUN_STARTED, label: "Plan #12 · fleet", changes: { "project" => "fleet", "job_type" => "plan" }, at: 4.hours.ago)
    add(Audit::Actions::INSTANCE_PROTECTED, label: "fleet", changes: { "project" => "elsewhere" }, at: 3.hours.ago) # not a project's form
    add(Audit::Actions::INSTANCE_PROTECTED, label: "lb (platform)", at: 2.hours.ago)
    get audit_log_path
    expect(rows.map { _1[3..4] }).to eq([ [ "lb (platform)", "" ], [ "fleet", "project: elsewhere" ], [ "Plan #12 · fleet", "project: fleet · job type: plan" ] ]) # no rename yet
    add(Audit::Actions::TENANTS_RENAMED, label: "Tenants", changes: { "legacy" => { "fleet" => "legacy/fleet" }, "mapped" => {} }, at: 1.hour.ago)
    add(Audit::Actions::INSTANCE_PROTECTED, label: "lb in platform (Legacy)")
    get audit_log_path
    expect(rows.map { _1[2..4] }).to eq([ [ "Instance protected", "lb in platform (Legacy)", "" ],
                                          [ "Projects became tenants", "Tenants", %(legacy: {"fleet":"legacy/fleet"} · mapped: {}) ],
                                          [ "Instance protected", "lb (platform (Legacy) Legacy)", "" ],
                                          [ "Instance protected", "fleet", "project: elsewhere" ],
                                          [ "Run started", "Plan #12 · fleet (Legacy) Legacy", "tenant: fleet (Legacy) Legacy · job type: plan" ] ])
    expect(page.css(".c-au .pill.off").size).to eq(3)
    expect(AuditEvent.where(action: Audit::Actions::RUN_STARTED).sole).to have_attributes(target_label: "Plan #12 · fleet", changeset: { "project" => "fleet", "job_type" => "plan" })
  end

  it "shows a step-up's purpose and reason in words" do
    add(Audit::Actions::SECOND_FACTOR_STEP_UP_FAILED, actor: operator, changes: { "purpose" => "approve", "reason" => "wrong", "attempts_left" => 4 })
    add(Audit::Actions::SECOND_FACTOR_STEP_UP_PASSED, actor: operator, changes: { "purpose" => "approve", "method" => "authenticator app", "valid_until" => "2026-12-03T14:27:00Z" })
    add(Audit::Actions::SECOND_FACTOR_LOCKED, actor: operator, changes: { "purpose" => "approve", "locked_until" => "not a time" })
    get log_path(action: Audit::Actions::SECOND_FACTOR_STEP_UP_FAILED)
    expect(rows.sole[4]).to eq("Wrong code · for approving a run · attempts left: 4")
    get log_path(action: Audit::Actions::SECOND_FACTOR_STEP_UP_PASSED)
    expect(rows.sole[4]).to eq("For approving a run · method: authenticator app · window until 14:27 UTC")
    get log_path(action: Audit::Actions::SECOND_FACTOR_LOCKED)
    expect(rows.sole[4]).to eq("for approving a run · locked until: not a time") # shown as recorded when it isn't a time
  end

  it "shows a purpose it no longer knows as recorded, and a reason in red only on a refusal (R70-9)" do
    add(Audit::Actions::SECOND_FACTOR_STEP_UP_PASSED, actor: operator, changes: { "purpose" => "retired_purpose" })
    add(Audit::Actions::OPERATOR_DISALLOWED, changes: { "reason" => "left the team" })
    get log_path(action: Audit::Actions::SECOND_FACTOR_STEP_UP_PASSED)
    expect(rows.sole[4]).to eq("For retired_purpose")
    get log_path(action: Audit::Actions::OPERATOR_DISALLOWED)
    expect(rows.sole[4]).to eq("reason: left the team")
    expect(page.css(".c-au svg")).to be_empty
  end

  describe "filters" do
    before do
      other = create(:operator, email: "alex@example.com")
      add(Audit::Actions::OPERATOR_ALLOWED, label: "alex@example.com", at: Time.utc(2026, 11, 30, 23, 59))
      add(Audit::Actions::SECOND_FACTOR_ENROLLED, actor: other, label: "alex@example.com", at: Time.utc(2026, 12, 1, 0, 0))
      add(Audit::Actions::SECOND_FACTOR_RESET, label: "operator@example.com", at: Time.utc(2026, 12, 2, 12, 0))
    end

    def actions(**params)
      get log_path(**params)
      rows.map { |r| r[2] }
    end

    it "filters by who, operator email, action, target and whole UTC days" do
      expect(actions(actor_type: "system")).to eq([ "Second factor reset", "Operator allowed" ])
      expect(actions(actor_type: "operator", actor: "ALEX")).to eq([ "Second factor set up" ])
      expect(actions(actor: "alex")).to eq([ "Second factor set up" ])
      expect(actions(action: "second_factor.reset")).to eq([ "Second factor reset" ])
      expect(actions(target: "alex@")).to eq([ "Second factor set up", "Operator allowed" ])
      expect(actions(from: "2026-12-01", to: "2026-12-01")).to eq([ "Second factor set up" ])
      expect(actions(to: "2026-11-30")).to eq([ "Operator allowed" ])
      expect(actions(actor_type: "system", actor: "alex")).to eq([ "Second factor reset", "Operator allowed" ]) # the system has no email
    end

    it "treats the wildcard characters of a search as text, and drops a NUL byte (R70-5)" do
      expect(actions(target: "%")).to eq([])
      expect(actions(actor: "_")).to eq([])
      expect(actions(target: "alex\0@")).to eq([ "Second factor set up", "Operator allowed" ])
      expect(response).to have_http_status(:ok)
    end

    it "matches the email an operator had at the time, as Who shows it (R70-8)" do
      Operator.find_by!(email: "alex@example.com").update!(email: "alexandra@example.com")
      expect(actions(actor: "alex@example.com")).to eq([ "Second factor set up" ])
      expect(actions(actor: "alexandra")).to eq([])
      expect(rows).to eq([])
    end

    it "keeps to whole UTC days whatever the app's time zone (R70-12)" do
      Time.use_zone("Pacific/Kiritimati") { expect(actions(from: "2026-12-01", to: "2026-12-01")).to eq([ "Second factor set up" ]) }
    end

    it "ignores unknown values and drops blank fields from the address, so a filtered view can be bookmarked" do
      get log_path(actor_type: "", actor: "", action: "", target: "alex", from: "", to: "")
      expect(response).to redirect_to(log_path(target: "alex"))
      get log_path(actor_type: "", action: "")
      expect(response).to redirect_to(audit_log_path)
      expect(actions(actor_type: "host", action: "operator.flew").size).to eq(3) # unknown values are ignored: everything
      get audit_log_path, params: { target: [ "a", "b" ] }
      expect(response).to have_http_status(:ok)
    end

    it "keeps the filters in the form and offers Clear" do
      get log_path(actor_type: "system", action: "second_factor.reset", target: "op")
      form = page.at_css("form#audit_filters")
      expect(form.at_css("select#actor_type option[selected]")["value"]).to eq("system")
      expect(form.at_css("select#action option[selected]")["value"]).to eq("second_factor.reset")
      expect(form.at_css("input#target")["value"]).to eq("op")
      expect(form.at_css("a[href='#{audit_log_path}']").text).to eq("Clear")
    end

    it "refuses a date that isn't one, and To before From, with no entries" do
      get log_path(from: "2026-02-30")
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("#from_error").text).to include("“2026-02-30” is not a real date")
      expect(page.at_css("input#from")["aria-invalid"]).to eq("true")
      expect(page.at_css(".list")).to be_nil

      get log_path(from: "tomorrow")
      expect(page.at_css("#from_error").text).to include("“tomorrow” is not a date")

      get log_path(from: "2026-12-02", to: "2026-12-01")
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("#to_error").text).to include("To is before From.")
    end

    it "says when nothing matches" do
      get log_path(target: "nobody")
      expect(page.at_css("#none").text).to eq("Nothing matches")
    end
  end

  describe "pages" do
    before do
      base = Time.utc(2026, 12, 1, 12)
      (AuditLog::PER_PAGE * 2 + 5).times { |i| add(Audit::Actions::OPERATOR_ALLOWED, label: "user#{i}@example.com", at: base + i.minutes) }
    end

    def labels = rows.map { |r| r[3] }

    it "pages older and newer by keyset, keeping the filters, with no page numbers" do
      get log_path(action: "operator.allowed")
      expect(labels.size).to eq(AuditLog::PER_PAGE)
      expect(labels.first).to eq("user104@example.com")
      expect(page.at_css("span[aria-disabled]").text).to eq("← Newer")
      older = page.at_css("a[rel=next]")["href"]
      expect(older).to include("action=operator.allowed", "before=")

      get older
      expect(labels.first).to eq("user54@example.com")
      get page.at_css("a[rel=next]")["href"]
      expect(labels).to eq((0..4).map { |i| "user#{4 - i}@example.com" })
      expect(page.at_css("a[rel=next]")).to be_nil

      get page.at_css("a[rel=prev]")["href"]
      expect(labels.first).to eq("user54@example.com")
      get page.at_css("a[rel=prev]")["href"]
      expect(labels.first).to eq("user104@example.com") # back on a full first page
    end

    it "starts from the newest for a cursor that is malformed, impossible, or both directions at once" do
      [ { before: "nonsense" }, { before: "2026-02-30T00:00:00Z,1" }, { before: "2026-13-01T00:00:00Z,1" }, { before: "2026-12-01T12:00:00Z,1", after: "2026-12-01T12:00:00Z,1" }, { after: "2026-12-01T12:00:00Z,0" } ].each do |cursor|
        get log_path(action: "operator.allowed", **cursor)
        expect(labels.first).to eq("user104@example.com"), cursor.inspect
      end
    end

    it "leads back to the first page from a hand-made cursor past the oldest entry" do
      get log_path(action: "operator.allowed", before: "2000-01-01T00:00:00.000000Z,1")
      expect(rows).to be_empty
      expect(page.at_css("a[rel=prev]")["href"]).to eq(log_path(action: "operator.allowed"))
    end
  end

  it "records the server's own request id, never one the client sent (R70-6)" do
    forged = { "X-Request-Id" => "forged-request-id" }
    OmniAuth.config.mock_auth[:google_oauth2] = google_auth
    post "/auth/google_oauth2", headers: forged
    follow_redirect!(headers: forged) # the callback records the sign-in
    event = AuditEvent.sole
    expect(event.action).to eq("operator.signed_in")
    expect(event.request_id).to match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/)
    expect(response.headers["X-Request-Id"]).to eq(event.request_id) # the id logs and the response carry
  end

  it "is read-only: no route writes to the audit log" do
    routes = Rails.application.routes.routes.select { |r| r.defaults[:controller] == "audit_events" }
    expect(routes.map { |r| [ r.verb, r.defaults[:action] ] }).to eq([ %w[GET index] ])
    expect(AuditEventsController.action_methods.to_a).to eq([ "index" ])
  end

  it "shows an empty log plainly" do
    delete_all = -> { ActiveRecord::Base.connection.execute("SET session_replication_role = replica"); AuditEvent.delete_all }
    delete_all.()
    get audit_log_path
    expect(page.text).to include("Nothing has been recorded yet")
  ensure
    ActiveRecord::Base.connection.execute("SET session_replication_role = origin")
  end
end
