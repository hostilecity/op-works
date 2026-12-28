require "rails_helper"

# The Tunnel tab's figures (CLOUDFLARE-TUNNEL-SERVICE): the instance's reads, the last hour's requests from their
# counters, and each route's DNS state as a plan of its root found it.
RSpec.describe TunnelRead do
  let(:now) { Time.zone.parse("2026-12-17 14:00:00 UTC") }
  let(:run) { Run.create!(job_type: "plan", parameters: { "root" => "apps" }, root: "apps", state: "succeeded", **Run.starter_columns(Audit::SYSTEM)) }

  before { new_tenant!("apps", root_written: true) }

  def read!(at, requests, errors = 0) = described_class.record!(tenant: "apps", name: "cloudflared", run: nil, state: "online", vm: { "requests" => requests, "errors" => errors }, now: at)

  it "keeps the last reads' counters, and gives the last hour's requests and errors from them" do
    expect(described_class.new.last_hour).to be_nil
    read!(now - 2.hours, 100, 1)
    read!(now - 55.minutes, 1000, 10)
    row = read!(now, 1600, 13)
    expect(row.samples.size).to eq(2) # the read two hours ago is past what is kept
    expect(row.last_hour(now:)).to eq(requests: 600, errors: 3, since_start: false)
    row = read!(now + 5.minutes, 40, 0) # restarted: lower counters
    expect(row.last_hour(now: now + 5.minutes)).to eq(requests: 40, errors: 0, since_start: true)
    expect(described_class.record!(tenant: "apps", name: "cloudflared", run: nil, state: "unreachable", now:).samples.size).to eq(3) # kept as it was
    expect(described_class.new(samples: [ [ now.iso8601, nil, nil ] ]).last_hour(now:)).to be_nil
  end

  it "says how old the read is" do
    row = read!(now, 1)
    expect(row.stale?(now: now + 10.minutes)).to be(false)
    expect(row.stale?(now: now + 16.minutes)).to be(true)
    expect(described_class.new.stale?).to be(false)
    expect(row).to be_online
    expect(described_class.for(Instance.new(tenant: "apps", name: "cloudflared"))).to eq(row)
  end

  it "records each tunnel's route records as a plan found them, emptying those the plan had none of" do
    plan = Runs::TerraformPlan.new(
      "configuration" => { "root_module" => { "module_calls" => { "tunnel_cloudflared" => {}, "tunnel_edge" => {}, "web" => {} } } },
      "prior_state" => { "values" => { "root_module" => { "child_modules" => [
        { "address" => "module.tunnel_cloudflared", "resources" => [ { "address" => 'module.tunnel_cloudflared.cloudflare_record.route["a.hostilecity.net"]' },
                                                                     { "address" => 'module.tunnel_cloudflared.cloudflare_record.route["b.hostilecity.net"]' },
                                                                     { "address" => 'module.tunnel_cloudflared.cloudflare_record.route["c.hostilecity.net"]' },
                                                                     { "address" => 'module.tunnel_cloudflared.cloudflare_record.route["e.hostilecity.net"]' },
                                                                     { "address" => "module.tunnel_cloudflared.cloudflare_zero_trust_tunnel_cloudflared.this" } ] }
      ] } } },
      "resource_drift" => [ { "address" => 'module.tunnel_cloudflared.cloudflare_record.route["b.hostilecity.net"]' } ],
      "resource_changes" => [
        { "address" => 'module.tunnel_cloudflared.cloudflare_record.route["b.hostilecity.net"]', "mode" => "managed", "change" => { "actions" => [ "update" ] } }, # puts it back
        { "address" => 'module.tunnel_cloudflared.cloudflare_record.route["c.hostilecity.net"]', "mode" => "managed", "change" => { "actions" => [ "update" ] } },
        { "address" => 'module.tunnel_cloudflared.cloudflare_record.route["d.hostilecity.net"]', "mode" => "managed", "change" => { "actions" => [ "create" ] } },
        { "address" => 'module.tunnel_cloudflared.cloudflare_record.route["a.hostilecity.net"]', "mode" => "managed", "change" => { "actions" => [ "no-op" ] } },
        { "address" => 'module.tunnel_cloudflared.cloudflare_record.route["e.hostilecity.net"]', "mode" => "managed", "change" => { "actions" => [ "delete" ] } },
        { "address" => "module.web.vsphere_virtual_machine.this", "mode" => "managed", "change" => { "actions" => [ "update" ] } }
      ]
    )
    # Records taken over from another tunnel, the root's own (TUNNEL-ROUTE-TAKEOVER).
    own = ->(name, vm) { { "address" => "cloudflare_record.route_#{name}", "expressions" => { "content" => { "references" => [ "module.tunnel_#{vm}.tunnel_id", "module.tunnel_#{vm}" ] } } } }
    taken = Runs::TerraformPlan.new(
      "configuration" => { "root_module" => { "module_calls" => { "tunnel_edge" => {} }, "resources" => [ own.("a_example_net", "edge"), own.("b_example_net", "edge"), own.("c_example_net", "edge"), own.("d_example_net", "edge") ] } },
      "prior_state" => { "values" => { "root_module" => { "resources" => %w[a c d gone].map { { "address" => "cloudflare_record.route_#{_1}_example_net" } } } } },
      "resource_drift" => [ { "address" => "cloudflare_record.route_c_example_net" } ],
      "resource_changes" => [ { "address" => "cloudflare_record.route_b_example_net", "mode" => "managed", "change" => { "actions" => [ "update" ], "importing" => { "id" => "z/r" } } },
                              { "address" => "cloudflare_record.route_d_example_net", "mode" => "managed", "change" => { "actions" => [ "update" ] } } ]
    )
    expect(taken.tunnel_records).to eq("edge" => { "a.example.net" => "in_place", "b.example.net" => "pending", "c.example.net" => "drifted", "d.example.net" => "differs" })
    records = plan.tunnel_records
    expect(records).to eq("cloudflared" => { "a.hostilecity.net" => "in_place", "b.hostilecity.net" => "drifted", "c.hostilecity.net" => "differs", "d.hostilecity.net" => "pending",
                                            "e.hostilecity.net" => "pending" }, "edge" => {})
    described_class.create!(tenant: "apps", name: "gone", dns: { "x.hostilecity.net" => "in_place" })
    described_class.record_dns!(tenant: "apps", records: records.merge("edge" => { "e.hostilecity.net" => "nonsense" }), run:, now:)
    expect(described_class.where(tenant: "apps").order(:name).pluck(:name, :dns, :dns_run_id)).to eq([
      [ "cloudflared", records["cloudflared"], run.id ], [ "edge", {}, run.id ], [ "gone", {}, run.id ]
    ])
    expect(described_class.find_by(name: "cloudflared")).to have_attributes(state: nil, read?: false, dns_read_at: now)
  end

  it "tells a record that isn't as main says from one not made yet, being taken over or being deleted" do
    record = { "address" => 'module.tunnel_edge.cloudflare_record.route["a.example.net"]', "mode" => "managed" }
    state = lambda do |actions, made: true, **change|
      Runs::TerraformPlan.new("prior_state" => { "values" => { "root_module" => { "child_modules" => [ { "resources" => made ? [ record ] : [] } ] } } },
                              "resource_changes" => [ record.merge("change" => { "actions" => actions, **change }) ]).tunnel_records.dig("edge", "a.example.net")
    end
    expect([ %w[update], %w[delete create], %w[create delete] ].map { state.(_1) }).to all(eq("differs"))
    expect([ state.(%w[create], made: false), state.(%w[update], "importing" => { "id" => "z/r" }), state.(%w[delete]) ]).to all(eq("pending"))
  end

  it "doesn't call a route's new record drifted because its tags, which nobody set, are read as an empty list" do
    record = { "address" => 'module.tunnel_edge.cloudflare_record.route["a.example.net"]' }
    state = lambda do |before, after, actions = "update"|
      drift = record.merge("change" => { "actions" => [ actions ], "before" => before, "after" => after })
      Runs::TerraformPlan.new("prior_state" => { "values" => { "root_module" => { "child_modules" => [ { "resources" => [ record ] } ] } } }, "resource_drift" => [ drift ], "resource_changes" => []).tunnel_records.dig("edge", "a.example.net")
    end
    expect(state.({ "tags" => nil }, { "tags" => [] })).to eq("in_place")
    expect([ state.({ "tags" => nil }, { "tags" => [ "by-hand" ] }), state.({ "tags" => [ "ours" ] }, { "tags" => [] }), state.({ "content" => "a", "tags" => nil }, { "content" => "b", "tags" => [] }), state.({ "tags" => nil }, nil, "delete") ]).to all(eq("drifted"))
  end
end
