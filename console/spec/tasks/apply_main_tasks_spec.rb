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

  it "opens one change for every tenant with instances, with what else it puts back, and says why it doesn't" do
    memory, cpus = %w[Memory vCPU].map { { "kind" => "outside", "resource" => "module.shop-1.vsphere_virtual_machine.this", "setting" => _1, "from" => "1", "to" => "2" } }
    Instance.find_by!(name: "shop-1").update!(drift: [ memory, cpus ])
    Instance.find_by!(name: "lab-1").update!(drift: [ memory.merge("resource" => "module.lab-1.vsphere_virtual_machine.this") ])
    said = run(ACTOR: operator.email)
    change = ChangeRequest.sole
    expect(said).to eq([ "lab: 1 other difference", "shop: 2 other differences", "Change ##{change.id}: Put 2 tenants back as they should be" ])
    expect(change).to have_attributes(kind: "put_back", state: "proposing", roots: %w[lab shop], requested_by_id: operator.id)
    expect(run(ACTOR: operator.email)).to eq([ "lab: left out. It is being put back.", "shop: left out. It is being put back.", "Nothing was opened. There is no tenant to put back." ])

    change.put_back_found!(left_out: { "lab" => "It couldn't be planned." }, as_is: [])
    change.update!(state: "applied")
    since = 1.minute.ago.utc
    Instance.find_by!(name: "lab-1").update!(drift: [])
    expect(run(ACTOR: operator.email, SINCE: since.strftime("%Y-%m-%dT%H:%M"))).to eq([ "Leaving out what was applied since #{since.strftime('%Y-%m-%d %H:%M')} UTC.", "shop: done already", "lab: no other differences",
                                                                                        "Change ##{ChangeRequest.maximum(:id)}: Put lab back as it should be" ])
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
