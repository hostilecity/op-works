require "rails_helper"

# A change's status (ChangePage#status) has a word, a colour and a mark of its own on every screen that lists changes: a
# kind nobody thought of there would read as another one, as one that waits for its instance once read "Approve it".
RSpec.describe "A change's status in lists", type: :helper do
  # Each status the page gives, from its source, so a new one is seen here: its kind and its words.
  given = Rails.root.join("app/models/change_page.rb").read[/  def status\n.*?\n  end\n/m] + Rails.root.join("app/models/change_page.rb").read[/  def applied_status\n.*?\n  end\n/m]
  statuses = given.scan(/\[ "(\w*)", (.+?) \]/)

  let(:words) do
    { "" => [ :wait, "Approve it" ], "run" => [ :run, "Under way" ], "held" => [ :held, "Waiting for db-1" ], "bad" => [ :bad, "Didn't finish" ], "ok" => [ :ok, "Done" ], "off" => [ :off, "Rejected" ] }
  end

  def page_of(kind, words)
    instance_double(ChangePage, status: [ kind, words ], steps: instance_double(ChangeSteps, doing: nil), title: instance_double(ChangeTitle, now: "Grow data"), headline: "Grow data didn't finish", retitled?: false)
  end

  it "is of a kind that every list has on purpose" do
    expect(statuses.size).to eq(given.scan(/\[ "/).size).and be >= 15
    kinds = statuses.map(&:first).uniq
    expect(kinds).to match_array(words.keys)
    [ ChangePage::GROUP_OF, ActivityHelper::CHANGE_KINDS ].each { |all| expect(all.keys).to match_array(kinds) }
    expect(ChangePage::GROUP_OF.values - ChangePage::GROUPS.keys).to eq([])
    expect(OverviewHelper::CHANGE_MARKS.keys).to match_array(kinds - [ "run" ]) # which has a spinner
    expect([ ActivityHelper::TILES, ServicesHelper::CHANGE_TILES ].map(&:keys)).to all(match_array(ActivityHelper::CHANGE_KINDS.values))
  end

  it "reads as what it is, and only one that waits for approval as something to approve" do
    said = { "held" => "Waiting for db-1", "ok" => "Done", "off" => "Rejected" }
    words.each do |kind, expected|
      page = page_of(kind, said.fetch(kind, "In progress"))
      expect(helper.change_row_status(page).first(2)).to eq(expected)
      expect(helper.list_status(*expected)).to include(ERB::Util.html_escape(expected.last))
      expect(helper.recent_mark(page)).to include("k #{{ "" => "wait", "held" => "off" }.fetch(kind, kind)}")
      expect(helper.service_change_tile(expected.first)).to include("ico")
      expect(RowStatus.new(kind: expected.first, label: "x").rank).to be_an(Integer)
    end
  end
end
