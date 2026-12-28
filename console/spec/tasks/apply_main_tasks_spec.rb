require "rails_helper"
require "rake"

# bin/rails tenants:apply_main (DNS-TTL): main applied to every tenant with instances, by a change of its own for each.
RSpec.describe "tenants:apply_main" do
  let(:operator) { create(:operator) }

  before(:all) { Rails.application.load_tasks if Rake::Task.tasks.none? { _1.name == "tenants:apply_main" } }

  before do
    Heartbeat.beat!("worker")
    %w[lab shop].each { |name| overview_tenant!(name).then { overview_vm!("#{name}-1", name) } }
    overview_tenant!("empty")
  end

  def run(**env)
    saved = env.keys.index_with { ENV[_1.to_s] }
    env.each { ENV[_1.to_s] = _2 }
    output = StringIO.new
    stdout, $stdout = $stdout, output
    Rake::Task["tenants:apply_main"].tap(&:reenable).invoke
    output.string.lines(chomp: true)
  ensure
    $stdout = stdout
    saved.each { ENV[_1.to_s] = _2 }
  end

  it "opens one for each tenant with instances, and says why it doesn't" do
    said = run(ACTOR: operator.email)
    lab, shop = ChangeRequest.order(:id).to_a
    expect(said).to eq([ "lab: change ##{lab.id}", "shop: change ##{shop.id}" ])
    expect([ lab, shop ]).to all(have_attributes(kind: "put_back", state: "proposing", requested_by_id: operator.id))
    expect(run(ACTOR: operator.email)).to eq([ "lab: It is being put back.", "shop: It is being put back." ])

    [ lab, shop ].each { _1.update!(state: "failed") }
    shop.update!(state: "applied")
    expect(run(ACTOR: operator.email, SINCE: 1.minute.ago.iso8601)).to eq([ "lab: change ##{ChangeRequest.maximum(:id)}", "shop: done already." ])
  end

  it "refuses an operator or a time it doesn't know" do
    expect { run(ACTOR: "nobody@example.com") }.to raise_error(SystemExit).and output(/\ARefused: /).to_stderr
    expect { run(ACTOR: operator.email, SINCE: "25:99") }.to raise_error(SystemExit).and output(/\ARefused: /).to_stderr
    expect(ChangeRequest.count).to eq(0)
  end
end
