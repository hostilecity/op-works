require "rails_helper"

# An instance's Sizes card (P5-SIZES, FR-5.5, AC-5.4; mockup instance-backups.html) and its CSV.
RSpec.describe "Instance sizes", :signed_in, type: :request do
  let!(:instance) { Instance.create!(project: "shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true) }

  def page = Nokogiri::HTML(response.body)

  def card = page.at_css("section[aria-labelledby=sizes_heading]")

  def sample(kind, subject, bytes, days_ago, capacity: nil)
    SizeSample.create!(project: "shadetree", name: "shadetree", kind:, subject:, bytes:, capacity:, taken_at: days_ago.days.ago)
  end

  it "says when nothing is measured yet" do
    get instance_path(instance)
    expect(card.text).to include("Not measured yet")
    expect(card.at_css("a[href$='sizes.csv']")).to be_nil
  end

  it "charts the largest app database, lists every subject with its change, and warns of a filesystem filling soon" do
    sample("database", "postgres", 9_000_000_000_000, 60) # the server's own database isn't charted
    sample("database", "shadetree_production", 60_000_000_000, 60)
    sample("database", "shadetree_production", 88_000_000_000, 0)
    sample("filesystem", "/srv/pgdata", 60_000_000_000, 60, capacity: 100_000_000_000)
    sample("filesystem", "/srv/pgdata", 90_000_000_000, 0, capacity: 100_000_000_000)
    sample("filesystem", "/", 9_000_000_000, 60, capacity: 20_000_000_000)
    sample("filesystem", "/", 8_000_000_000, 0, capacity: 20_000_000_000)
    sample("filesystem", "/boot", 1, 0, capacity: 2)
    get instance_path(instance)
    expect(card.at_css("svg[role=img]")["aria-label"]).to start_with("shadetree_production, size over the last 90 days")
    expect(card.css("svg circle title").map(&:text).last).to end_with("82 GB")
    expect(card.text).to include("/srv/pgdata is expected to fill by", "+26.1 GB", "Not growing", "Needs a week of samples", "about 20 days from now")
    expect(card.css("tbody tr").map { _1.at_css("td").text.split.first }).to eq(%w[postgres shadetree_production / /boot /srv/pgdata])
  end

  it "downloads the window's samples as CSV, quoting what needs it" do
    sample("filesystem", "/mnt/a,b", 5, 1, capacity: 10)
    sample("database", "shadetree_production", 7, 1)
    sample("database", "shadetree_production", 6, 100) # outside the window
    get sizes_instance_path(instance, format: :csv)
    expect(response.media_type).to eq("text/csv")
    rows = response.body.lines(chomp: true)
    expect(rows.first).to eq("taken_at,kind,subject,bytes,capacity")
    expect(rows.drop(1).map { _1.split(",", 2).last }).to contain_exactly("database,shadetree_production,7,", "filesystem,\"/mnt/a,b\",5,10")
  end
end
