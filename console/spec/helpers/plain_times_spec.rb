require "rails_helper"

# A new screen writes its times through LocalTimeHelper (LOCAL-TIME, FR-S.6), which this finds in what is written, and
# spec/system/accessibility_spec.rb in what is shown.
RSpec.describe "Times written on screens" do # rubocop:disable RSpec/DescribeClass -- every view and helper
  # What has no time of day, in the reader's zone: a month, a day, a weekday. And LocalTimeHelper itself.
  let(:allowed) do
    [ %r{\Aapp/helpers/local_time_helper\.rb:}, /strftime\("%-d %B"\)/, /strftime\(["']%B %Y["']\)/, /strftime\("%A"\)/, /Time\.iso8601\(/, /strftime\((?:day|at)\.year == .*%-d %B %Y"\)/, /local\(.+\)\.to_date\.(?:to_fs\(:long\)|iso8601)/ ]
  end

  it "go through local_time" do
    found = Rails.root.glob("app/{views,helpers}/**/*.{rb,erb}").flat_map do |file|
      file.readlines.each_with_index.filter_map { |line, i| "#{file.relative_path_from(Rails.root)}:#{i + 1}: #{line.strip}" if line.match?(/strftime|to_fs\(:(?:db|long|short)|\biso8601\b|\.utc\b|datetime:/) }
    end
    expect(found.reject { |line| allowed.any? { line.match?(_1) } }).to eq([])
  end
end
