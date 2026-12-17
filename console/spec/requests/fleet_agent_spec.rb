require "rails_helper"

# Settings → Fleet agent (FR-1.5, ADR 0013; mockup fleet-agent.html): the version new VMs install, proposed as a change.
RSpec.describe "Fleet agent", :signed_in, type: :request do
  let!(:totp_secret) { enrol_second_factor(operator).first }
  let(:manifest) { "https://fleet.lan/api/v1/releases/0.2.0/manifest" }
  let(:tag) { "https://raw.githubusercontent.com/hostilecity/fleet-cmdb/refs/tags/agent-v0.2.0/agent/release-keys/current.pub" }

  def page = Nokogiri::HTML(response.body)

  def checks = page.css("#checks > span").map { _1.text.squish }.drop(1)[0..-2] # the last says whether another change is open

  def propose(version = "0.2.0", code: totp_code(totp_secret))
    post fleet_agent_path, params: { agent_version_request: { version: }, second_factor_code: code }
  end

  before do
    Integration.for("fleet_cmdb").update!(settings: { "url" => "https://fleet.lan", "certificate_sha256" => nil })
    stub_request(:get, manifest).to_return(status: 200, body: "{}")
    stub_request(:get, tag).to_return(status: 200, body: "untrusted comment: key\n")
  end

  it "says the version in git applies until the console sets one, and proposes one as a change with a code" do
    get fleet_agent_path
    expect(page.css("nav[aria-label=Settings] a[aria-current=page]").map(&:text)).to eq([ "Fleet agent" ])
    expect(page.text).to include("Not read yet: the next plan of a tenant's root", "No fleet agent changes yet.")
    seen = Run.create!(job_type: "plan", root: "legacy/fleet", state: "succeeded", finished_at: Time.utc(2026, 12, 5, 18), commit_sha: "d" * 40, agent_version: "0.1.1",
                       **Run.starter_columns(Audit::SYSTEM))
    get fleet_agent_path
    expect(page.at_css(".font-mono.text-3xl").text).to eq("0.1.1")
    expect(page.text).to include("on main at ddddddd, read by a plan 5 Dec 18:00 UTC", "0.1.1 was set in git before the console")
    propose("0.1.1")
    expect(page.text).to include("Version is the version on main already") # caught before any check or change (review R106-1)
    expect(seen.reload.agent_version).to eq("0.1.1")
    expect { propose }.to change(ChangeRequest, :count).by(1).and change(Run, :count).by(1)
    change = ChangeRequest.last
    expect(change).to have_attributes(kind: "agent_version", root: ChangeRequest.agent_version_root, files: [ { "agent_version" => "0.2.0" } ],
                                      target_path: "tf-config/generated/fleet_agent.tfvars", title: "Fleet agent 0.2.0 for new instances", agent_version: "0.2.0")
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:notice]).to start_with("Proposed fleet agent 0.2.0.")
    expect(AuditEvent.find_by!(action: "change_request.proposed").changeset)
      .to eq("files" => [ "tf-config/generated/fleet_agent.tfvars" ], "fleet_agent_version" => [ "0.1.1", "0.2.0" ])
    get change_request_path(change)
    expect(page.text).to include("tf-config/generated/fleet_agent.tfvars")
  end

  it "shows the version merged last and the history, and refuses the same version or one while another is pending" do
    set = ChangeRequest.propose!(root: ChangeRequest.agent_version_root, title: "t", files: [ { "agent_version" => "0.1.5" } ], kind: "agent_version", actor: operator)
    expect(set.agent_version).to eq("0.1.5")
    propose("0.3.0")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.text).to include("Change ##{set.id} to 0.1.5 is still open: one fleet agent change at a time, so wait for it to finish")
    expect(page.at_css("#checks").text).to include("Change ##{set.id} to 0.1.5 is still open")
    set.update!(state: "waiting_for_approval")
    propose("0.3.0")
    expect(page.text).to include("so approve or reject it first")
    set.update!(state: "failed", merge_sha: "c" * 40, merged_at: Time.utc(2026, 12, 5, 17, 40)) # merged, its apply stopped: still pending (review R106-2)
    propose("0.3.0")
    expect(page.text).to include("so use Plan again on its page first")
    set.update!(state: "applied", merge_sha: "c" * 40, merged_at: Time.utc(2026, 12, 5, 17, 40), approved_by_label: "approver@example.com")
    get fleet_agent_path
    expect(page.at_css(".font-mono.text-3xl").text).to eq("0.1.5")
    expect(page.text).to include("change ##{set.id}, merged 5 Dec 17:40 UTC, approved by approver@example.com")
    expect(page.css("section[aria-labelledby=history_heading] tbody tr").map { |tr| tr.css("td").map { _1.text.squish } })
      .to eq([ [ "0.1.5", "##{set.id}", operator.email, "Applied" ] ])
    propose("0.1.5")
    expect(page.text).to include("Version is the version on main already")
    Run.create!(job_type: "plan", root: "legacy/fleet", state: "succeeded", finished_at: Time.utc(2026, 12, 5, 18), agent_version: "0.1.5", **Run.starter_columns(Audit::SYSTEM))
    get fleet_agent_path # a plan read it after the merge: the change still names it
    expect(page.text).to include("change ##{set.id}, merged")
    Run.create!(job_type: "plan", root: "legacy/fleet", state: "succeeded", finished_at: Time.utc(2026, 12, 5, 19), agent_version: "0.1.6", **Run.starter_columns(Audit::SYSTEM))
    get fleet_agent_path # main changed by hand since: what the plan read wins
    expect(page.at_css(".font-mono.text-3xl").text).to eq("0.1.6")
    set.update!(state: "failed")
    get fleet_agent_path
    expect(page.css("section[aria-labelledby=history_heading] tbody td").last.text).to eq("Merged 5 Dec 17:40 UTC")
  end

  it "opens nothing when a check fails, saying which, or the version isn't a bare release" do
    propose("v0.2")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.text).to include("Version must be a bare release such as 0.2.0")
    stub_request(:get, manifest).to_return(status: 404)
    stub_request(:get, tag).to_return(status: 404)
    expect { propose }.not_to change(ChangeRequest, :count)
    expect(page.at_css("[role=alert]").text).to include("Nothing was opened.", "fleet-cmdb doesn't serve 0.2.0")
    expect(checks).to eq([ "fleet-cmdb doesn't serve 0.2.0: import the release in fleet-cmdb first, or new instances would fail to enroll",
                           "No tag agent-v0.2.0 in hostilecity/fleet-cmdb on GitHub: publish the release there first" ])
    stub_request(:get, manifest).to_return(status: 502)
    stub_request(:get, tag).to_return(status: 500)
    propose
    expect(checks).to eq([ "fleet-cmdb answered HTTP 502 for release 0.2.0: nothing was opened, try again",
                           "GitHub answered HTTP 500 for agent-v0.2.0: nothing was opened, try again" ])
    stub_request(:get, manifest).to_timeout
    stub_request(:get, tag).to_raise(SocketError)
    propose
    expect(checks).to eq([ "Couldn't reach fleet-cmdb (fleet.lan didn't answer within 4 seconds): nothing was opened, try again",
                           "Couldn't reach GitHub (couldn't reach raw.githubusercontent.com (SocketError)): nothing was opened, try again" ])
    Integration.for("fleet_cmdb").update!(settings: { "url" => nil })
    propose
    expect(checks.first).to eq("fleet-cmdb's address isn't set: Settings, Integrations, fleet-cmdb")
  end

  it "checks fleet-cmdb with its pinned certificate, and needs a code" do
    pin = ([ "AB" ] * 32).join(":")
    Integration.for("fleet_cmdb").update!(settings: { "url" => "https://fleet.lan", "certificate_sha256" => pin })
    expect(Integrations::Http).to receive(:new).with(pin:, timeout: 4).and_call_original
    allow(Integrations::Http).to receive(:new).with(timeout: 4).and_call_original
    allow_any_instance_of(Integrations::Http).to receive(:check_pin) # proved against a real TLS server in http_spec.rb
    propose
    expect(response).to have_http_status(:redirect)
    expect { propose("0.3.0", code: "000000") }.not_to change(ChangeRequest, :count)
  end

  it "says another change is waiting when it wins the race for the file" do
    allow(ChangeRequest).to receive(:propose!).and_raise(ActiveRecord::RecordNotUnique)
    propose
    expect(page.text).to include("Another fleet agent change was just proposed: see it below.")
  end

  it "refuses a malformed form with 400" do
    post fleet_agent_path, params: { agent_version_request: "x", second_factor_code: totp_code(totp_secret) }
    expect(response).to have_http_status(:bad_request)
  end
end
