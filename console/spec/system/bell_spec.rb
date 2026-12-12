require "rails_helper"

# The bell and the account menu stay open across a live refresh's morph (TOPBAR-BELL): the keep-open controller stops
# the morph from taking away the open attribute the server's markup doesn't have, while the list inside updates.
RSpec.describe "The bell across a live refresh", type: :system do
  def failed_plan(project) = Run.create!(job_type: "plan", state: "failed", failure_reason: "exit_status", parameters: { "project" => project }, project:,
                                         finished_at: Time.current, **Run.starter_columns(Audit::SYSTEM))

  # What a broadcast refresh delivers to the page (Turbo::StreamsChannel.broadcast_refresh_to :runs).
  def refresh = page.execute_script(%(document.body.insertAdjacentHTML("beforeend", '<turbo-stream action="refresh"></turbo-stream>')))

  it "keeps the bell and the account menu open on Activity while the list updates" do
    failed_plan("fleet")
    sign_in_in_browser
    visit activity_path
    find("details.bell > summary").click
    find("details[data-controller=keep-open]:not(.bell) > summary").click
    expect(page).to have_css("details.bell[open] .bell-badge", text: "1")
    expect(page).to have_css("details:not(.bell)[open]", text: "Your account")

    shadetree = failed_plan("shadetree")
    refresh
    expect(page).to have_css("details.bell[open] .bell-badge", text: "2")
    expect(page).to have_css("details.bell[open] a.bell-item", text: "Plan ##{shadetree.id}")
    expect(page).to have_css("details:not(.bell)[open]", text: "Your account")
    expect(page).to have_css("tbody tr", count: 2) # the page itself refreshed too
  end
end
