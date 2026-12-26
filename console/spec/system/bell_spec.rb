require "rails_helper"

# The top bar's menus, the bell and the account menu (TOPBAR-BELL), with the top-menu controller: one open at a time,
# Escape and a click outside close them, and a live refresh's morph leaves them open while the list inside updates.
RSpec.describe "The top bar's menus", type: :system do
  def failed_plan(name) = Run.create!(job_type: "plan", state: "failed", failure_reason: "exit_status", parameters: { "root" => "legacy/#{name}" }, root: "legacy/#{name}",
                                         finished_at: Time.current, **Run.starter_columns(Audit::SYSTEM))

  def failed_run(job_type) = Run.create!(job_type:, parameters: {}, state: "failed", failure_reason: "error", finished_at: Time.current, **Run.starter_columns(Audit::SYSTEM))

  # What a broadcast refresh delivers to the page (Turbo::StreamsChannel.broadcast_refresh_to :runs).
  def refresh = page.execute_script(%(document.body.insertAdjacentHTML("beforeend", '<turbo-stream action="refresh"></turbo-stream>')))

  def bell_summary = find("details.bell > summary")

  def account_summary = find("details[data-controller=top-menu]:not(.bell) > summary")

  def focused = page.evaluate_script("document.activeElement.closest('details')?.className ?? document.activeElement.tagName")

  before do
    Heartbeat.beat!("worker")
    failed_plan("fleet")
    sign_in_in_browser
    visit other_activity_path
  end

  it "keeps the bell open on Activity while a live refresh updates its list, and the account menu too" do
    bell_summary.click
    expect(page).to have_css("details.bell[open] .bell-badge", text: "1")

    aliases = failed_run("alias_sync")
    refresh
    expect(page).to have_css("details.bell[open] .bell-badge", text: "2")
    expect(page).to have_css("details.bell[open] a.bell-item", text: "Couldn't read the firewall's aliases")
    expect(page).to have_css("details.bell a[href='#{run_path(aliases)}']")
    expect(page).to have_css(".list > .tn", count: 2) # the page itself refreshed too

    account_summary.click
    expect(page).to have_css("details:not(.bell)[open]", text: "Your account")
    failed_run("pull_reconcile")
    refresh
    expect(page).to have_css("details.bell .bell-badge", text: "3")
    expect(page).to have_css("details:not(.bell)[open]", text: "Your account")
  end

  it "opens one menu at a time, and closes it on Escape, focus back on its summary, or on a click outside" do
    bell_summary.click
    expect(page).to have_css("details.bell[open]")
    account_summary.click
    expect(page).to have_css("details:not(.bell)[open]")
    expect(page).to have_no_css("details.bell[open]")
    bell_summary.click
    expect(page).to have_css("details.bell[open]")
    expect(page).to have_no_css("details:not(.bell)[open]")

    find("details.bell a.bell-item").send_keys(:escape)
    expect(page).to have_no_css("details[open]")
    expect(focused).to eq("bell")

    account_summary.click
    expect(page).to have_css("details:not(.bell)[open]")
    find("main h1").click
    expect(page).to have_no_css("details[open]")
  end
end
