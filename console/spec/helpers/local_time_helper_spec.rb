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

  it "says a job's sentence in the reader's zone, as it is when it has no time or was made for a page" do
    Current.operator = Operator.new(time_zone: "America/New_York")
    said = helper.with_local_times("<b> newest 2026-12-07 02:00:05 UTC, read 1 Jan 03:00 UTC, not 31 Feb 03:00 UTC or at 03:00 UTC.")
    expect(said).to be_html_safe
    times = Nokogiri::HTML.fragment(said).css("time")
    expect(times.map { [ _1.text, _1["datetime"] ] }).to eq([ [ "6 Dec 21:00:05", "2026-12-07T02:00:05Z" ], [ "31 Dec 22:00", "2027-01-01T03:00:00Z" ] ])
    expect(said).to start_with("&lt;b&gt; newest <time").and(end_with(", not 31 Feb 03:00 UTC or at 03:00 UTC."))
    expect(helper.with_local_times("At 2026-13-45 99:00:00 UTC")).to eq("At 2026-13-45 99:00:00 UTC")
    expect([ nil, "No time", helper.with_times("At %s", helper.local_time(time)) ].map { helper.with_local_times(_1) }).to eq([ nil, "No time", helper.with_times("At %s", helper.local_time(time)) ])
  end

  it "names a moment's zone and has UTC beside it, for what is done to it" do
    Current.operator = Operator.new(time_zone: "America/New_York")
    expect(helper.exact_moment_words(time)).to eq("26 Dec 2026 21:05:00 New York time (27 Dec 2026 02:05:00 UTC)")
    shown = Nokogiri::HTML.fragment(helper.exact_moment(time, zone: TimeZones["Asia/Tokyo"]))
    expect([ shown.text, shown.css("time").map { _1["datetime"] }.uniq ]).to eq([ "27 Dec 2026 11:05:00 Tokyo time (27 Dec 2026 02:05:00 UTC)", [ "2026-12-27T02:05:00Z" ] ])
    expect(Nokogiri::HTML.fragment(helper.exact_moment(time, zone: TimeZones["UTC"])).text).to eq("27 Dec 2026 02:05:00 UTC")
    expect(Nokogiri::HTML.fragment(helper.with_local_times("as at 2026-12-27 02:05:00 UTC.", exact: true)).text).to eq("as at 26 Dec 2026 21:05:00 New York time (27 Dec 2026 02:05:00 UTC).")
  end

  it "keeps the seconds and the year where they are shown, in the hover too" do
    Current.operator = Operator.new(time_zone: "America/New_York")
    expect(%i[seconds exact].map { [ shown(_1).text, shown(_1)["title"] ] }).to eq([ [ "21:05:00", "27 Dec 2026 02:05:00 UTC" ], [ "26 Dec 2026 21:05:00", "27 Dec 2026 02:05:00 UTC" ] ])
  end

  it "cuts a sentence before a time, not in it" do
    text = "Restored as at 2026-12-20 07:00:00 UTC. Check it"
    expect((18..40).map { helper.cut_sentence(text, _1) }.uniq).to eq([ "Restored as at..." ])
    expect(helper.cut_sentence(text, 41)).to eq("Restored as at 2026-12-20 07:00:00 UTC...")
    expect(helper.cut_sentence("Off since 7 Dec 02:00 UTC, and more", 24)).to eq("Off since...")
    expect([ helper.cut_sentence(text, 200), helper.cut_sentence(nil, 9) ]).to eq([ text, "" ])
  end

  it "escapes what goes into a sentence" do
    expect(helper.with_times("%s by %s", helper.local_time(time), "<i>")).to end_with("</time> by &lt;i&gt;")
  end
end
