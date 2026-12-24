require "rails_helper"

# The Overview's network (OVERVIEW-V2): who is on it, who reaches whom from the rules on main, and where it all goes.
RSpec.describe NetworkMap do
  let(:map) do
    instances = Instance.current.to_a
    described_class.new(TenantsList.new(tenants: Tenant.current.ordered.to_a, instance_rows: instances.map { row(_1) }, services: []))
  end

  def row(instance) = InstancesHelper::InstanceRow.new(instance:, state: [ :ok, "Running" ], chips: [], disk: nil)

  def words = map.cards.to_h { [ _1.name, map.words(_1) ] }

  def reaches = map.reaches.map { [ _1.from, _1.to, _1.ports ] }

  it "has a card for each new tenant, one for the instances on a legacy network, and one line for each two that reach each other" do
    sample_network!
    expect(map.lanes.transform_values { |cards| cards.map(&:name) }).to eq("public" => %w[analytics media shop], "protected" => %w[build payments Legacy], "private" => %w[identity])
    expect(map.cards.find(&:legacy?)).to have_attributes(key: "legacy:protected", names: %w[lb proxy-1], free: 0)
    expect(map.cards.find { _1.name == "shop" }).to have_attributes(free: 8)
    expect(words).to eq("shop" => "Reaches payments on 5432. Reached by identity on 443", "payments" => "Reaches identity on 443. Reached by shop on 5432", "identity" => "Reaches shop on 443. Reached by payments on 443",
                        "build" => "Reaches analytics on 443. Reached by Legacy on 22", "analytics" => "Reached by build on 443", "Legacy" => "Reaches build on 22", "media" => nil) # and none from the internet
    expect(map.drawing).to be_drawn
    expect(map.drawing.lines.map(&:label)).to match_array(%w[5432 443 443 443 22])
    expect(map.unplaced).to be_empty
  end

  it "has the Legacy card's instances by name, whatever order they are read in" do
    %w[proxy-1 lb web-9].each { |name| overview_vm!(name, "legacy/platform", network: "protected") }
    lists = [ Instance.current.order(:name), Instance.current.order(name: :desc) ].map do |instances|
      TenantsList.new(tenants: Tenant.current.ordered.to_a, instance_rows: instances.map { row(_1) }, services: [])
    end
    expect(lists.map { |list| described_class.new(list).cards.find(&:legacy?).names }).to eq([ %w[lb proxy-1 web-9] ] * 2)
  end

  it "has what it leaves out for a tenant's own page, from instances' own files too" do
    overview_tenant!("shop")
    inbound!("shop", "web-1", "443", [ "internet", nil ])
    own = { "api" => { "network" => "tenant", "tenant" => "shop", "grants" => [ { "from" => "internet", "wan_port" => 9443 }, { "from" => "tenant", "source" => "payments" } ], "egress" => [ { "alias" => "Mail" } ] },
            "lb" => { "network" => "protected", "grants" => [ { "from" => "internet", "wan_port" => 1 } ], "egress" => [ { "alias" => "Other" } ] } }
    list = TenantsList.new(tenants: Tenant.current.ordered.to_a, instance_rows: [], services: [])
    found = described_class.new(list, instance_files: own)
    expect([ found.internet_ports("shop"), found.aliases("shop"), found.internet_ports("payments") ]).to eq([ %w[8443 9443], %w[Mail], [] ])
  end

  it "takes only what main has, joins every rule of two tenants, and names a legacy network when there are several" do
    overview_tenant!("shop")
    overview_tenant!("payments", posture: "protected")
    vms = { "ledger-1" => { "host" => "ledger-1.example.net", "ports" => { "https" => { "ports" => %w[443], "protocol" => "TCP" }, "dns" => { "ports" => [ "53", "8000:8010" ], "protocol" => "UDP" } } } }
    target = ->(id, port) { { "id" => id, "vm" => "ledger-1", "port" => port } }
    rules = [ { "id" => "r000001", "from" => "tenant", "source" => "shop", "targets" => [ target.("t000001", "https"), target.("t000002", "dns") ] },
              { "id" => "r000002", "from" => "network", "source" => "public", "targets" => [ target.("t000003", "https") ] },
              { "id" => "r000003", "from" => "tenant", "source" => "gone", "targets" => [ target.("t000004", "https") ] } ]
    tenant_file!("payments", { "vms" => vms, "rules" => rules })
    tenant_file!("shop", { "rules" => [] }).update_columns(state: "waiting_for_approval", merge_sha: nil, merged_at: nil)
    vm_file!("lb", { "network" => "protected", "host" => "lb.example.net", "exposures" => { "web" => { "ports" => [ "80" ], "protocol" => "TCP/UDP" } }, "egress" => [],
                     "grants" => [ { "id" => "g000001", "exposure" => "web", "from" => "network", "source" => "public" }, { "id" => "g000002", "exposure" => "web", "from" => "internet", "wan_port" => 8443 } ] })
    overview_vm!("lb", "legacy/platform", network: "protected")
    overview_vm!("old", "legacy/platform", network: nil)
    expect(reaches).to eq([ [ "legacy:public", "legacy:protected", [ "80/tcp/udp" ] ], [ "legacy:public", "payments", [ "443" ] ], [ "shop", "payments", [ "53/udp", "443", "8000-8010/udp" ] ] ])
    expect(words["shop"]).to eq("Reaches payments on 53/udp, 443, and 8000-8010/udp")
    expect(words["payments"]).to eq("Reached by Legacy public on 443 and shop on 53/udp, 443, and 8000-8010/udp")
    expect(map.cards.find { _1.key == "legacy:public" }.places).to eq([]) # a rule lets it in, so it is said, with none left on it
    expect(map.unplaced).to eq(%w[old])
    expect(described_class.on(%w[1 2 3 4 5])).to eq("on 5 ports")
  end

  it "leaves out a tenant's rule to itself, and shows an instance that has left the legacy network on its tenant alone" do
    overview_tenant!("shop")
    overview_vm!("web-1", "shop")
    inbound!("shop", "web-1", "443", [ "tenant", "shop" ])
    expect(map.reaches).to eq([])
    expect(words).to eq("shop" => nil)
    overview_tenant!("platform", posture: "protected")
    overview_vm!("moved", "legacy/platform", network: "tenant")
    list = TenantsList.new(tenants: Tenant.current.ordered.to_a, instance_rows: [], services: [])
    expect([ list.legacy_places, list.legacy_tenants ]).to eq([ {}, {} ])
    again = described_class.new(TenantsList.new(tenants: Tenant.current.ordered.to_a, instance_rows: Instance.current.map { row(_1) }, services: []))
    expect(again.cards.to_h { [ _1.name, _1.names ] }).to eq("shop" => %w[web-1], "platform" => %w[moved])
    overview_vm!("old", "legacy/platform", network: "protected")
    overview_vm!("older", "legacy/fleet", network: "protected")
    shared = TenantsList.new(tenants: Tenant.current.ordered.to_a, instance_rows: Instance.current.map { row(_1) }, services: [])
    expect([ shared.legacy_places.transform_values(&:size), shared.legacy_tenants ]).to eq([ { "protected" => 2 }, {} ]) # two legacy tenants' own: neither's page
  end

  it "counts an instance's own access file in a tenant as that tenant's" do
    overview_tenant!("shop")
    overview_tenant!("build", posture: "protected")
    overview_vm!("web-1", "shop")
    vm_file!("web-1", { "network" => "tenant", "tenant" => "shop", "host" => "web-1.example.net", "exposures" => { "web" => { "ports" => [ "443" ], "protocol" => "TCP" } }, "egress" => [],
                        "grants" => [ { "id" => "g000001", "exposure" => "web", "from" => "tenant", "source" => "build" } ] })
    expect(reaches).to eq([ [ "build", "shop", [ "443" ] ] ])
  end

  describe NetworkMap::Drawing do
    let(:drawing) { described_class }

    def card(name, posture = "public") = NetworkMap::Card.new(key: name, name:, posture:, tenant: name, places: [])

    def draw(lanes, reaches)
      cards = Tenants::POSTURES.zip(lanes).to_h { |posture, names| [ posture, names.map { card(_1, posture) } ] }
      drawing.new(cards, reaches.map { |from, to, *ports| NetworkMap::Reach.new(from:, to:, ports: ports.presence || [ "443" ]) })
    end

    # Points along an SVG path of M, H, V and C, close enough to find any card they would cross.
    def points(path)
      at = nil
      path.scan(/([MHVC])([^MHVC]*)/).flat_map do |command, rest|
        numbers = rest.scan(/-?\d+(?:\.\d+)?/).map(&:to_f)
        from = at
        case command
        when "M" then [ at = numbers ]
        when "H", "V"
          at = command == "H" ? [ numbers[0], from[1] ] : [ from[0], numbers[0] ]
          (0..60).map { |i| from.zip(at).map { |a, b| a + ((b - a) * i / 60.0) } }
        else
          curve = [ from, *numbers.each_slice(2) ]
          at = curve.last
          (0..60).map { |i| t = i / 60.0; [ 0, 1 ].map { |axis| curve.zip([ (1 - t)**3, 3 * t * ((1 - t)**2), 3 * t * t * (1 - t), t**3 ]).sum { |point, weight| point[axis] * weight } } }
        end
      end
    end

    def crossed(drawn)
      drawn.lines.flat_map do |line|
        points(line.path).flat_map { |x, y| drawn.boxes.select { x > _1.left + 1 && x < _1.right - 1 && y > _1.top + 1 && y < _1.top + drawing::HEIGHT - 1 } }.uniq.map { [ line.keys, _1.card.key ] }
      end
    end

    # Whether a label covers a card or another label.
    def covered(drawn)
      labels = drawn.lines.reject { _1.x.nil? }.map { drawing::Label.new(x: _1.x, y: _1.y, width: (_1.label.length * 6) + 16) } # as the page draws them
      labels.combination(2).select { |a, b| a.hits?(b) } + labels.select { |label| drawn.boxes.any? { label.right > _1.left && label.left < _1.right && label.y + 9 > _1.top && label.y - 9 < _1.top + drawing::HEIGHT } }
    end

    it "never crosses a card with a line, nor covers one with a label, whatever the tenants and rules" do
      random = Random.new(20_261_223)
      drawn = Array.new(250) do
        lanes = %w[a b c].map { |lane| Array.new(random.rand(0..6)) { |i| "#{lane}#{i}" } }
        pairs = lanes.flatten.permutation(2).to_a.shuffle(random:).first(random.rand(0..18))
        draw(lanes, pairs.map { |pair| [ *pair, *%w[22 443 5432].first(random.rand(1..3)) ] }).tap do |one|
          expect(crossed(one)).to eq([]), "#{lanes} #{pairs}"
          expect(covered(one)).to eq([]), "#{lanes} #{pairs}"
        end
      end
      expect(drawn.count(&:drawn?)).to be > 150
      expect(drawn.count { !_1.drawn? }).to be > 0 # a port with no room: the page shows cards
    end

    it "keeps tenants that reach each other near, those joined to none last, and is the same each time" do
      lanes = [ %w[a z m], %w[p q r], %w[x] ]
      reaches = [ %w[z r], %w[x r], %w[m p] ]
      one = draw(lanes, reaches)
      rows = one.boxes.to_h { [ _1.card.key, _1.row ] }
      expect(rows["z"]).to eq(rows["r"]).and eq(rows["x"])
      expect(rows["m"]).to eq(rows["p"])
      expect([ rows["a"], rows["q"] ]).to eq([ 2, 2 ])
      expect(draw(lanes.map(&:reverse), reaches.reverse).lines.map(&:path)).to match_array(one.lines.map(&:path))
    end

    it "draws one line for two that reach each other, with both arrowheads and all their ports" do
      one = draw([ %w[a b], [], [] ], [ %w[a b 443], %w[b a 22] ])
      expect(one.lines.sole).to have_attributes(ends: [ true, true ], label: "↓443 ↑22", keys: %w[a b])
      expect(draw([ %w[a], %w[b], [] ], [ %w[b a 443], %w[a b 5432] ]).lines.sole.label).to eq("←443 →5432") # never as if both went both ways
      expect(draw([ %w[a], %w[b], [] ], [ %w[a b 443], %w[b a 443] ]).lines.sole).to have_attributes(ends: [ true, true ], label: "443")
      expect(draw([ %w[a], %w[b], [] ], [ %w[a b 22 80 443], %w[b a 5432] ]).lines.sole.label).to eq("→3 ←1 ports")
      expect(draw([ %w[a], %w[b], [] ], [ %w[a b 443] ]).lines.sole.ends).to eq([ false, true ])
      expect([ %w[443], %w[443 5432], %w[22 80 443], %w[8000-8010 9000-9010] ].map { drawing.label(_1) }).to eq([ "443", "443, 5432", "3 ports", "2 ports" ])
    end

    it "gives a label room beside its words, an arrow counting as two figures" do
      expect(%w[443 ↓443\ ↑22 →3\ ←1\ ports].map { drawing.width(_1) }).to eq([ 36, 78, 96 ])
    end

    it "isn't drawn with more rows than read well" do
      full = draw([ (1..6).map { "a#{_1}" }, [], [] ], [])
      expect(full).to be_drawn
      expect(full.height).to eq(864)
      many = draw([ (1..7).map { "a#{_1}" }, [], [] ], [ %w[a1 a2] ])
      expect(many).not_to be_drawn
      expect(many.lines).to eq([])
      expect(draw([ [], [], [] ], []).height).to eq(444)
    end
  end
end
