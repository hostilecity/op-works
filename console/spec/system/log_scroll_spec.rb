require "rails_helper"

# The run page's log follows its newest line (owner, 2026-12-22): Auto-scroll beside its heading, ticked at first. Lines
# arrive here as RunLog's broadcasts bring them, through Turbo itself.
RSpec.describe "A run's log, live", type: :system do
  let(:operator) { Operator.find_by!(email: "operator@example.com") }
  let(:run) { Run.create!(job_type: "propose", state: "running", root: "legacy/fleet", started_at: 1.minute.ago, **Run.starter_columns(operator)) }

  before do
    sign_in_in_browser
    lines!(1..200)
  end

  def lines!(numbers) = numbers.map { |i| RunLogLine.create!(run:, position: i, stream: "out", text: "line #{i}") }

  def turbo(stream) = page.execute_script("Turbo.renderStreamMessage(arguments[0])", stream)

  def arrives(numbers)
    html = ApplicationController.render(partial: "runs/log_lines", locals: { lines: lines!(numbers) })
    turbo(%(<turbo-stream action="append" target="run_#{run.id}_log"><template>#{html}</template></turbo-stream>))
    expect(page).to have_css("#run_#{run.id}_log li", text: "line #{numbers.last}", visible: :all)
    settled
  end

  # Two frames: one for the controller's, one for the browser to report the scroll.
  def settled = page.evaluate_async_script("requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(arguments[0], 20)))")

  def box(script) = page.evaluate_script("(box => #{script})(document.getElementById('run_#{run.id}_log'))")

  def from_end = box("box.scrollHeight - box.clientHeight - box.scrollTop")

  def scroll_to(top)
    box("(box.scrollTop = #{top}, true)")
    settled
  end

  it "opens at the end and follows new lines, without scrolling the page" do
    page.current_window.resize_to(1400, 500) # so the page scrolls too
    visit run_path(run)
    expect(page).to have_checked_field("Auto-scroll")
    settled
    expect(from_end).to be <= 1
    expect(box("box.scrollTop")).to be > 0
    arrives(201..240)
    expect(from_end).to be <= 1
    expect(page.evaluate_script("document.documentElement.scrollHeight > window.innerHeight && window.scrollY === 0")).to be(true)
    page.current_window.resize_to(390, 500) # narrower: the box's lines may wrap
    settled
    expect(from_end).to be <= 1
  end

  it "stops when the reader scrolls up, and follows again once ticked or scrolled back to the end" do
    visit run_path(run)
    settled
    scroll_to(300)
    expect(page).to have_unchecked_field("Auto-scroll")
    arrives(201..220)
    expect(box("box.scrollTop")).to eq(300)
    check "Auto-scroll"
    settled
    expect(from_end).to be <= 1
    arrives(221..240)
    expect(from_end).to be <= 1

    scroll_to(300)
    expect(page).to have_unchecked_field("Auto-scroll")
    scroll_to("box.scrollHeight")
    expect(page).to have_checked_field("Auto-scroll")
    arrives(241..260)
    expect(from_end).to be <= 1
  end

  # As a finger dragging slowly on a phone: each move is a pixel or two, with lines arriving meanwhile.
  it "lets a small move up go, and stays there as lines arrive" do
    visit run_path(run)
    settled
    top = box("box.scrollTop")
    scroll_to(top - 2)
    expect(page).to have_unchecked_field("Auto-scroll")
    arrives(201..210)
    expect(box("box.scrollTop")).to eq(top - 2)
    scroll_to("box.scrollHeight - box.clientHeight - 3") # near enough to the end
    expect(page).to have_checked_field("Auto-scroll")
    arrives(211..220)
    expect(from_end).to be <= 1
  end

  it "is unticked by hand, from the keyboard too, and stays where it is" do
    visit run_path(run)
    settled
    page.execute_script("document.getElementById('run_#{run.id}_log_auto_scroll').focus()")
    page.send_keys(:space)
    expect(page).to have_unchecked_field("Auto-scroll")
    top = box("box.scrollTop")
    arrives(201..220)
    expect(box("box.scrollTop")).to eq(top)
    page.send_keys(:space)
    settled
    expect(from_end).to be <= 1
  end

  it "keeps the choice through a live refresh's morph, and starts ticked on the next page load" do
    visit run_path(run)
    settled
    scroll_to(300)
    lines!(201..210)
    morph = lambda do
      html = ApplicationController.render(partial: "runs/log", locals: { id: "run_#{run.id}_log", lines: run.log_lines.order(:position), hidden: 0 })
      turbo(%(<turbo-stream action="replace" method="morph" targets="[data-controller='log-scroll']"><template>#{html}</template></turbo-stream>))
    end
    morph.call
    expect(page).to have_css("#run_#{run.id}_log li", text: "line 210", visible: :all)
    settled
    expect(page).to have_unchecked_field("Auto-scroll")
    expect(box("box.scrollTop")).to eq(300)
    check "Auto-scroll"
    lines!(211..230)
    morph.call
    expect(page).to have_css("#run_#{run.id}_log li", text: "line 230", visible: :all)
    settled
    expect(page).to have_checked_field("Auto-scroll")
    expect(from_end).to be <= 1
    scroll_to(300)
    visit run_path(run)
    expect(page).to have_checked_field("Auto-scroll")
  end

  it "opens at the line that says why it failed, and follows nothing until the reader goes to the end" do
    run.update_columns(state: "failed", failure_reason: "exit_status", cause: { "kind" => "other", "from" => 90, "to" => 90, "tool" => "terraform" })
    visit run_path(run, line: 90, anchor: "log_line_90")
    settled
    expect(page).to have_unchecked_field("Auto-scroll")
    middle = box("(line => line.getBoundingClientRect().top - box.getBoundingClientRect().top)(document.getElementById('log_line_90'))")
    expect(middle).to be_between(0, box("box.clientHeight"))
    at = box("box.scrollTop")
    arrives([ 201 ])
    expect(box("box.scrollTop")).to eq(at)
  end
end
