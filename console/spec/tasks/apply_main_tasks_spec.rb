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

  it "opens one for each tenant with instances, with what else it puts back, and says why it doesn't" do
    memory, cpus = %w[Memory vCPU].map { { "kind" => "outside", "resource" => "module.shop-1.vsphere_virtual_machine.this", "setting" => _1, "from" => "1", "to" => "2" } }
    Instance.find_by!(name: "shop-1").update!(drift: [ memory, cpus ])
    said = run(ACTOR: operator.email)
    lab, shop = ChangeRequest.order(:id).to_a
    expect(said).to eq([ "lab: change ##{lab.id}, no other differences", "shop: change ##{shop.id}, 2 other differences" ])
    expect([ lab, shop ]).to all(have_attributes(kind: "put_back", state: "proposing", requested_by_id: operator.id))
    expect(run(ACTOR: operator.email)).to eq([ "lab: It is being put back.", "shop: It is being put back." ])

    [ lab, shop ].each { _1.update!(state: "failed") }
    shop.update!(state: "applied")
    Instance.find_by!(name: "lab-1").update!(drift: [ { "kind" => "outside", "resource" => "module.lab-1.vsphere_virtual_machine.this", "setting" => "Memory", "from" => "1", "to" => "2" } ])
    since = 1.minute.ago.utc
    expect(run(ACTOR: operator.email, SINCE: since.strftime("%Y-%m-%dT%H:%M"))).to eq([ "Leaving out what was applied since #{since.strftime('%Y-%m-%d %H:%M')} UTC.", "lab: change ##{ChangeRequest.maximum(:id)}, 1 other difference", "shop: done already." ])
  end

  it "takes SINCE as UTC, or in the zone it names" do
    { "2026-12-28T18:00" => "18:00", "2026-12-28T13:00-05:00" => "18:00" }.each do |given, utc|
      expect(run(ACTOR: operator.email, SINCE: given).first).to eq("Leaving out what was applied since 2026-12-28 #{utc} UTC.")
    end
  end

  it "refuses no operator, and an operator or a time it doesn't know" do
    expect { run(ACTOR: "nobody@example.com") }.to raise_error(SystemExit).and output(/\ARefused: /).to_stderr
    [ nil, " " ].each { |none| expect { run(ACTOR: none) }.to raise_error(SystemExit).and output("Refused: pass ACTOR=<an operator's email>\n").to_stderr }
    expect { run(ACTOR: operator.email, SINCE: "soon") }.to raise_error(SystemExit).and output(/\ARefused: /).to_stderr
    expect { run(ACTOR: operator.email, SINCE: "25:99") }.to raise_error(SystemExit).and output(/\ARefused: /).to_stderr
    expect(ChangeRequest.count).to eq(0)
  end
end
