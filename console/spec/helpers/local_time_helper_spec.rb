require "rails_helper"

# Every time on a screen (LOCAL-TIME, FR-S.6): in the reader's zone, with the exact UTC time kept.
RSpec.describe LocalTimeHelper do
  let(:time) { Time.utc(2026, 12, 27, 2, 5) } # Saturday evening in New York

  before { travel_to(Time.utc(2026, 12, 27, 4)) }

  def shown(*, **) = Nokogiri::HTML.fragment(helper.local_time(time, *, **)).at_css("time")

  it "is in the reader's zone, whose day it follows, with UTC on hover" do
    Current.operator = Operator.new(time_zone: "America/New_York")
    expect(shown.to_h).to eq("datetime" => "2026-12-27T02:05:00Z", "title" => "27 Dec 02:05 UTC")
    expect(%i[moment weekday near clock day].map { shown(_1).text }).to eq([ "26 Dec 21:05", "Sat 26 Dec 21:05", "today 21:05", "21:05", "Saturday, 26 December" ])
    expect(shown(:near, capital: true).text).to eq("Today 21:05")
    travel_to(Time.utc(2026, 12, 27, 6)) { expect(shown(:near).text).to eq("yesterday 21:05") }
    travel_to(Time.utc(2026, 12, 26, 4)) { expect(shown(:near).text).to eq("tomorrow 21:05") }
    travel_to(Time.utc(2026, 12, 30)) { expect(shown(:near).text).to eq("Sat 26 Dec 21:05") }
  end

  it "says UTC while the reader's zone isn't known, or is UTC" do
    expect([ nil, Operator.new, Operator.new(time_zone: "UTC") ].map { Current.operator = _1; shown.text }.uniq).to eq([ "27 Dec 02:05 UTC" ])
    expect(helper.local_time(nil)).to be_nil
  end
end
