require "rails_helper"

# A new screen writes its times through LocalTimeHelper (LOCAL-TIME, FR-S.6), which this finds in what is written, and
# spec/system/accessibility_spec.rb in what is shown.
RSpec.describe "Times written on screens" do # rubocop:disable RSpec/DescribeClass -- every view and helper
  # Each way to write a time that isn't LocalTimeHelper's: a format of its own, and a time put into the page as it is.
  PLAIN = [ /strftime|\bto_(?:fs|formatted_s)\b/, /\biso8601\b|\.utc\b|\bdatetime:/, /(?<![\w.])(?:l|localize|I18n\.l)[ (]/, /(?:_at|\btime|\bnow|\bcurrent)\)?\.(?:to_s|inspect|to_date|to_time)\b/,
            /<%=\s*[\w.@&()\[\]:"]*(?:_at|\.time)\s*%>/, /#\{[\w.@&()\[\]:"]*(?:_at|\.time)\}/ ].freeze
  # The parts of a line that are something else: reading a time, a date that has no hour or zone, a number, a container's log, which stays in UTC.
  OTHER = [ /Time\.iso8601\(/, /family\.support_ends\.strftime\("%B %Y"\)/, /local\((?:Time\.current|time|yield\(_1\))\)\.to_date/, /\.to_fs\(:delimited\)/, /<time><%= time\.to_s\[11, 8\] %>/ ].freeze

  def plain?(line) = OTHER.reduce(line) { |rest, part| rest.gsub(part, "") }.match?(Regexp.union(PLAIN))

  it "go through local_time" do
    files = Rails.root.glob("app/{views,helpers}/**/*.{rb,erb}").reject { _1.basename.to_s == "local_time_helper.rb" }
    found = files.flat_map { |file| file.readlines.each_with_index.filter_map { |line, i| "#{file.relative_path_from(Rails.root)}:#{i + 1}: #{line.strip}" if plain?(line) && !line.strip.start_with?("#") } }
    expect(found).to eq([])
  end

  it "are found however they are written, also beside one that is allowed" do
    [ 'time.utc.strftime("%-d %B")', "<%= run.created_at %>", '"at #{run.created_at}"', "run.created_at.to_s", "<%= l(run.created_at) %>", "I18n.l(time)", "run.finished_at.to_fs(:short)",
      'family.support_ends.strftime("%B %Y") + at.strftime("%H:%M")', "local(Time.current).to_date + run.created_at.to_date" ].each { |line| expect(plain?(line)).to be(true), line }
    [ "local_time(run.created_at)", 'family.support_ends.strftime("%B %Y")', "url(time)", "label (x)", "<%= local_time(run.created_at) %>" ].each { |line| expect(plain?(line)).to be(false), line }
  end
end
