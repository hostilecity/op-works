require "rails_helper"

# JSON in the maintenance page's place, on an instance's page (MAINTENANCE-JSON, FR-6.8; mockups maintenance-json*.html): the
# choice, what is refused, what is sent while it is on, and changing it.
RSpec.describe "Maintenance with JSON", :signed_in, type: :request do
  include_context "a tunnel with maintenance"

  let!(:db) { instance!("db-1") }
  let(:busy) { { "code" => 503, "body" => %({\n  "error": "<b>maintenance</b>"\n}) } }
  let(:digest) { MaintenanceAnswer.load(busy).digest }

  def page = Nokogiri::HTML(response.body)

  def text(css) = page.at_css(css)&.text&.squish

  def show(instance = web, **params) = get(instance_path(instance, **params))

  def turn(turn, **maintenance) = post(maintenance_instance_path(web), params: { turn:, maintenance: })

  def line = [ text("#maintenance_line .msg").to_s.sub(/, \d s\b/, ", moments"), page.css("#maintenance_line .end a").map(&:text) ]

  # What the form has: the choice, the code and the JSON.
  def form = [ page.at_css("input[name='maintenance[answer]'][checked]")["value"], page.at_css("#maintenance_code")["value"], page.at_css("#maintenance_json").text.delete_prefix("\n") ]

  # On, with JSON, by the console and by the tunnel.
  def sending!(found = {})
    on!
    Maintenance.sole.update!(answer: busy, last_json: busy)
    found!(tunnel, [ "web-1" ], answers: { "web-1" => digest }, **found)
  end

  before do
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: "engineer" }, secret: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk=\n-----END OPENSSH PRIVATE KEY-----", actor: operator) }
    routes!(tunnel, "app.example.net" => "web-1", "shop.example.net" => "db-1")
    enrol_second_factor(operator)
    OperatorSession.update_all(second_factor_valid_until: 8.hours.from_now)
  end

  it "offers the page, chosen, or JSON, which starts from the last one" do
    show(dialog: "maintenance", turn: "on")
    expect(form).to eq([ "page", "503", MaintenanceAnswer::FIRST["body"] ])
    Maintenance.create!(instance: web, last_json: { "code" => 429, "body" => "[]" })
    show(dialog: "maintenance", turn: "on")
    expect(form).to eq([ "page", "429", "[]" ])
  end

  it "turns on with either, the page having no JSON whatever its fields hold" do
    turn("on", answer: "page", code: "999", json: "{")
    expect(response).to redirect_to(instance_path(web, tab: "overview"))
    expect(switches.last.maintenance).not_to have_key("answer")
    expect(Maintenance.sole).to have_attributes(on: true, answer: nil, last_json: nil)
    switches.last.update!(state: "failed", failure_reason: "not_switched", finished_at: Time.current)
    Maintenance.sole.update!(on: false)
    turn("on", answer: "json", code: "503", json: busy["body"].gsub("\n", "\r\n"))
    expect(switches.last.maintenance).to include("answer" => busy)
    expect(switches.last.maintenance).not_to have_key("change")
    expect(Maintenance.sole).to have_attributes(on: true, answer: busy, last_json: busy)
  end

  it "refuses what can't be sent at its field, keeps what was typed, and asks for no code" do
    OperatorSession.update_all(second_factor_valid_until: nil)
    turn("on", answer: "json", code: "302", json: %({"a": 1\n"b": </textarea>}))
    expect(response).to have_http_status(:unprocessable_content)
    expect(form).to eq([ "json", "302", %({"a": 1\n"b": </textarea>}) ])
    expect([ text("#maintenance_code_error"), text("#maintenance_json_error") ]).to eq([ "Use 200, or a code from 400 to 599", "This isn't valid JSON: see line 2" ])
    expect(page.at_css("#maintenance_json")["aria-describedby"]).to eq("maintenance_json_error maintenance_json_hint")
    expect(switches).to be_empty
    expect(Maintenance.count).to eq(0)
    expect(MaintenanceRequest.new(name: "web-1", turn: "on", sends: { choice: "json", code: "302", body: "" }).submit!(actor: operator)).to be_nil
    # Without the dialog's script, the page that asks for the code carries it all.
    turn("on", answer: "json", code: "503", json: busy["body"])
    expect(response).to have_http_status(:forbidden)
    expect(page.css("input[type=hidden][name^=maintenance]").map { _1["value"] }).to eq([ "json", "503", busy["body"] ])
  end

  it "says while it is on that JSON is sent, and shows it as text" do
    sending!
    show(tab: "settings")
    expect(line).to match([ /\AVisitors to app\.example\.net get JSON with code 503\. On since .+, by jane@example\.com\.\z/, [ "See the JSON", "Change" ] ])
    show(tab: "settings", dialog: "maintenance_json")
    expect(page.at_css("#maintenance_json_dialog pre").text.delete_prefix("\n")).to eq(busy["body"])
    expect(text("#maintenance_json_dialog dl")).to eq("Hostnameapp.example.netHTTP code503")
    Maintenance.sole.update!(answer: nil)
    found!(tunnel, [ "web-1" ])
    show(dialog: "maintenance_json")
    expect(page.at_css("#maintenance_json_dialog")).to be_nil
    expect(line.last).to eq([ "See the page", "Change" ])
  end

  it "changes it with the same form, which says nothing of other sites, as none drops" do
    sending!
    show(dialog: "maintenance", turn: "on")
    expect([ text("#maintenance_dialog h2"), text("#maintenance_what"), text("#maintenance_dialog .svc-df") ]).to eq([ "What visitors get", "Visitors to app.example.net get this until maintenance is turned off.", "Cancel Change" ])
    expect(page.at_css("#maintenance_others")).to be_nil
    expect(form).to eq([ "json", "503", busy["body"] ])
    OperatorSession.update_all(second_factor_valid_until: nil)
    turn("on", answer: "json", code: "200", json: "[]")
    expect(page.text.squish).to include("Enter your code to change what visitors to web-1 get")
    OperatorSession.update_all(second_factor_valid_until: 8.hours.from_now)
    turn("on", answer: "json", code: "200", json: "[]")
    expect(switches.last.maintenance).to include("change" => true, "before" => "on", "sent" => digest, "answer" => { "code" => 200, "body" => "[]" })
    show
    expect([ line, page.at_css(".top #maintenance_open") ]).to eq([ [ "Waiting to change what visitors get, moments", [ "Details" ] ], nil ])
    Run.create!(job_type: "service_apply", root: "edge", state: "running", parameters: { "tenant" => "edge", "instance" => "tunnel-1" }, heartbeat_at: Time.current, started_at: Time.current, **Run.starter_columns(operator))
    allow_any_instance_of(MaintenanceBoard).to receive(:busy).and_return("change")
    show
    expect(line.first).to eq("What visitors get changes after tunnel-1's running change, moments")
    switches.last.update!(state: "running", started_at: 2.minutes.ago)
    allow_any_instance_of(MaintenanceBoard).to receive(:busy).and_call_original
    show
    expect(line.first).to eq("Changing what visitors get, 2 min")
  end

  # A form left open while someone else turned it off.
  it "never turns it on again with a Change, once it is off or on its way" do
    sending!(at: 10.minutes.ago)
    show(dialog: "maintenance", turn: "on")
    expect(page.at_css("#maintenance_dialog input[name=change]")["value"]).to eq("1")
    change = -> { post(maintenance_instance_path(web), params: { turn: "on", change: "1", maintenance: { answer: "json", code: "200", json: "[]" } }) }
    said = -> { [ response.status, text("#maintenance_dialog h2"), text("#maintenance_dialog [role=alert]"), page.at_css("#maintenance_dialog .btn").key?("disabled") ] }
    refused = [ 422, "What visitors get", "Maintenance was turned off meanwhile. Nothing was changed.", true ]
    off = switch!("off", state: "queued", at: Time.current)
    change.()
    expect(said.()).to eq(refused)
    off.update!(state: "succeeded", finished_at: Time.current, maintenance: off.maintenance.merge("outcome" => "switched"))
    Maintenance.sole.update!(on: false, tunnels: [], answer: nil)
    change.()
    expect(said.()).to eq(refused)
    expect([ switches.count, Maintenance.sole.on ]).to eq([ 1, false ])
    show(dialog: "maintenance", turn: "on")
    expect(page.at_css("#maintenance_dialog input[name=change]")).to be_nil
    turn("on", answer: "page")
    expect(switches.count).to eq(2) # turned on by its own form
  end

  it "looks again under the switch's lock, and says so when it is no longer known to be on" do
    sending!(at: 10.minutes.ago)
    asked = MaintenanceRequest.new(name: "web-1", turn: "on", change: true, sends: { choice: "json", code: "200", body: "[]" })
    expect(asked.stop).to be_nil
    Maintenance.sole.update!(on: false, tunnels: [], answer: nil) # between the look and the press
    found!(tunnel, [])
    expect(asked.submit!(actor: operator)).to be_nil
    expect(asked.errors[:base]).to eq([ "Maintenance was turned off meanwhile. Nothing was changed." ])
    Maintenance.sole.update!(on: true, tunnels: [ tunnel.id ], answer: busy)
    [ { page: false }, { ready: false }, { loaded: false } ].each do |holds| # no answer, the tunnel down, and not known
      found!(tunnel, [ "web-1" ], answers: { "web-1" => digest }, **holds)
      expect(MaintenanceRequest.new(name: "web-1", turn: "on", change: true).stop.message).to eq("Maintenance changed meanwhile. Nothing was changed: look at it again.")
    end
    expect(switches).to be_empty
  end

  it "says when a change didn't work, and starts Retry from what was asked" do
    sending!(at: 5.minutes.ago)
    switch!("on", outcome: "put_back", before: "on", sent: digest, change: true, answer: { "code" => 200, "body" => "[]" })
    show
    expect(line).to eq([ "What visitors get didn't change. Details", [ "Retry" ] ])
    expect(page.at_css(".top #maintenance_open").text.squish).to eq("Turn off maintenance")
    show(dialog: "maintenance", turn: "on")
    expect(form).to eq([ "json", "200", "[]" ])
  end

  it "asks where the tunnel sends something else than was set here" do
    sending!(wrong: [ "web-1" ])
    show
    expect(line).to eq([ "Visitors don't get what is set here for maintenance. Change it, or turn maintenance off.", [ "Change", "Turn off" ] ])
    Maintenance.sole.update!(on: false, tunnels: [], answer: nil)
    found!(tunnel, [ "web-1" ], answers: { "web-1" => digest })
    show
    expect(line.first).to eq("The maintenance JSON is up, but the console has maintenance off. Which is right?")
  end

  it "names the JSON wherever the page would be" do
    sending!(page: false)
    show
    expect(line.first).to eq("The maintenance JSON isn't answering. Visitors get an error.")
    found!(tunnel, [ "web-1" ], answers: { "web-1" => digest })
    switch!("off", outcome: "put_back", before: "on", sent: digest, at: Time.current)
    show
    expect(line.first).to eq("Maintenance didn't turn off. Visitors still get the maintenance JSON. Details")
    web.update!(in_state: false, in_git: false, removed_at: Time.current)
    show(tunnel, dialog: "maintenance", turn: "off", app: "web-1")
    expect(text("#maintenance_what")).to eq("web-1 is retired, so visitors to app.example.net get an error instead of the maintenance JSON.")
  end
end
