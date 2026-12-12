require "rails_helper"

# One change to an instance's access (ACCESS-POLICIES, FR-6.2, FR-6.3, FR-6.5), proposed in the network project.
RSpec.describe AccessRequest do
  let(:operator) { create(:operator) }
  let(:fleet) { Instance.create!(project: "fleet", name: "fleet", address: "module.fleet", in_git: true, in_state: true, dns_name: "fleet-vm.hostilecity.net") }
  let!(:ci) { Instance.create!(project: "platform", name: "ci", address: "module.ci", in_git: true, in_state: true, dns_name: "ci-vm.hostilecity.net") }

  def request(operation, params = {}) = described_class.new(instance: fleet, operation:, params:)

  # main has the state a merged access change left.
  def merged(state)
    ChangeRequest.create!(project: "network", title: "x", kind: "access", state: "applied", merge_sha: "c" * 40, merged_at: Time.current,
                          files: [ { "access" => { "name" => "fleet", "state" => state } } ], **ChangeRequest.requested_by(operator))
  end

  def generated(instance, network)
    ChangeRequest.create!(project: instance.project, title: "x", kind: "request", state: "applied", merge_sha: "d" * 40, merged_at: Time.current,
                          files: [ { "write" => { "name" => instance.name, "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest",
                                                  "image_ovf" => "/rails/storage/images/d.ova", "network" => network } } ], **ChangeRequest.requested_by(operator))
  end

  def base = { "network" => "protected", "host" => "fleet-vm.hostilecity.net", "exposures" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } }, "grants" => [], "egress" => [] }

  it "exposes ports on an instance whose network it knows, as a change of its access file in the network project" do
    generated(fleet, "protected")
    change = request("expose", name: "postgres", ports: "5432", protocol: "TCP").submit!(actor: operator)
    expect(change).to have_attributes(project: "network", kind: "access", target_path: "tf-config/projects/network/access_fleet.tf", instance_name: "fleet",
                                      title: "Expose postgres on fleet")
    expect(change.files.first["access"]["state"]).to include("network" => "protected", "exposures" => { "postgres" => { "ports" => [ "5432" ], "protocol" => "TCP" } })
    expect(Run.last).to have_attributes(job_type: "propose", project: "network")
    expect(request("expose", name: "web", ports: "80", protocol: "TCP").refusal).to eq("Change ##{change.id} for fleet's access is still open.")
  end

  it "asks for the network of an instance from before the console, and takes port ranges with a dash" do
    form = request("expose", name: "web", ports: "8000-8010", protocol: "TCP")
    expect(form.network_known?).to be(false)
    expect(form.submit!(actor: operator)).to be_nil
    expect(form.errors.full_messages).to eq([ "Choose the network fleet is on: its file doesn't say" ])
    change = request("expose", name: "web", ports: "8000-8010", protocol: "TCP", network: "public").submit!(actor: operator)
    expect(change.files.first["access"]["state"]).to include("network" => "public", "exposures" => { "web" => { "ports" => [ "8000:8010" ], "protocol" => "TCP" } })
  end

  it "grants from an instance, a network or the internet, and asks to confirm a grant OPNsense can't enforce" do
    merged(base)
    generated(ci, "private")
    change = request("grant", exposure: "postgres", from: "instance", source: "ci", reason: "CI runs migrations").submit!(actor: operator)
    grant = change.files.first["access"]["state"]["grants"].sole
    expect(grant).to include("exposure" => "postgres", "from" => "instance", "source" => "ci", "source_host" => "ci-vm.hostilecity.net", "source_network" => "private", "reason" => "CI runs migrations")
    expect(change.title).to eq("Grant postgres on fleet to instance ci")
    change.update!(state: "rejected")

    same = request("grant", exposure: "postgres", from: "network", source: "protected")
    expect(same.submit!(actor: operator)).to be_nil
    expect(same.errors.full_messages.sole).to start_with("The source is on fleet's own network")
    expect(request("grant", exposure: "postgres", from: "network", source: "protected", confirm_same_network: "1").submit!(actor: operator).title)
      .to eq("Grant postgres on fleet to network protected")
    ChangeRequest.last.update!(state: "rejected")

    expect(request("grant", exposure: "postgres", from: "internet", wan_port: "8443").submit!(actor: operator).title).to eq("Grant postgres on fleet to the internet")
    held = Instance.create!(project: "fleet", name: "web", address: "module.web", in_git: true, in_state: true, dns_name: "web-vm.hostilecity.net")
    expect(described_class.new(instance: held, operation: "expose", params: { name: "x", ports: "1", protocol: "TCP", network: "public" })).to be_valid
    expect(ChangeRequest.access_states["fleet"].last["grants"].last["wan_port"]).to eq(8443) # the open change counts
    ChangeRequest.last.update!(state: "rejected")
    merged(base.merge("grants" => [ { "id" => "g000003", "exposure" => "postgres", "from" => "internet", "wan_port" => 8443 } ]))
    expect(request("grant", exposure: "postgres", from: "internet", wan_port: "8443").tap(&:validate).errors.full_messages)
      .to eq([ "WAN port 8443 is forwarded to fleet already: two forwards of one port conflict" ])
    other = ChangeRequest.create!(project: "network", title: "x", kind: "access", state: "applied", merge_sha: "e" * 40, merged_at: Time.current,
                                  files: [ { "access" => { "name" => "web", "state" => base.merge("host" => "web-vm.hostilecity.net", "grants" => [ { "id" => "g000004", "exposure" => "postgres", "from" => "internet", "wan_port" => 9000 } ]) } } ],
                                  **ChangeRequest.requested_by(operator))
    expect(other).to be_persisted
    expect(request("grant", exposure: "postgres", from: "internet", wan_port: "9000").tap(&:validate).errors.full_messages)
      .to eq([ "WAN port 9000 is forwarded to web already: two forwards of one port conflict" ])
    merged(base)
    expect(request("grant", exposure: "postgres", from: "internet", wan_port: "port").tap(&:validate).errors.full_messages).to eq([ "The WAN port must be a number" ])
    expect(request("grant", exposure: "postgres", from: "instance", source: "ghost").tap(&:validate).errors.full_messages).to eq([ "Ghost isn't an instance a grant can come from" ])
  end

  it "needs a source instance's network, from its file, its access file or the form" do
    merged(base)
    form = request("grant", exposure: "postgres", from: "instance", source: "ci")
    expect(form.tap(&:validate).errors.full_messages).to eq([ "The console doesn't know ci's network: choose it as the source's network" ])
    expect(request("grant", exposure: "postgres", from: "instance", source: "ci", source_network: "private")).to be_valid
  end

  it "revokes, stops exposing (with its grants), allows and stops egress, and deletes a file left empty" do
    merged(base.merge("grants" => [ { "id" => "g000001", "exposure" => "postgres", "from" => "network", "source" => "public" } ],
                      "egress" => [ { "id" => "e000001", "alias" => "fastly_public", "ports" => "443", "protocol" => "TCP" } ]))
    revoke = request("revoke", id: "g000001").submit!(actor: operator)
    expect(revoke.files.first["access"]["state"]["grants"]).to eq([])
    revoke.update!(state: "rejected")
    expect(request("revoke", id: "g999999").tap(&:validate).errors.full_messages).to eq([ "That grant isn't on main" ])

    expect(request("egress", alias: "github_meta", ports: "443", protocol: "TCP").tap(&:validate).errors.full_messages)
      .to eq([ "Github_meta isn't an alias OPNsense listed at the last sync: make it in OPNsense, then Sync now" ])
    OpnsenseAlias.create!(name: "github_meta", alias_type: "urljson", seen_at: Time.current)
    egress = request("egress", alias: "github_meta", ports: "443", protocol: "TCP", reason: "runner").submit!(actor: operator)
    expect(egress.files.first["access"]["state"]["egress"].map { _1["alias"] }).to eq(%w[fastly_public github_meta])
    expect(egress.title).to eq("Allow fleet egress to github_meta")
    egress.update!(state: "rejected")

    unegress = request("unegress", id: "e000001").submit!(actor: operator)
    expect(unegress.title).to eq("Stop fleet's egress to an alias")
    unegress.update!(state: "rejected")
    expect(request("unegress", id: "e999999").tap(&:validate).errors.full_messages).to eq([ "That egress grant isn't on main" ])

    merged(base)
    gone = request("unexpose", name: "postgres").submit!(actor: operator)
    expect(gone).to have_attributes(files: [ { "delete" => "tf-config/projects/network/access_fleet.tf" } ], title: "Stop exposing postgres on fleet")
  end

  it "refuses an unknown operation, a second exposure of a name, a change of nothing, and an instance without DNS" do
    merged(base)
    expect(request("explode").tap(&:validate).errors.full_messages).to eq([ "Choose what to change." ])
    expect(request("expose", name: "postgres", ports: "5432", protocol: "TCP").tap(&:validate).errors.full_messages).to eq([ "Postgres is exposed already" ])
    expect(request("unexpose", name: "web").tap(&:validate).errors.full_messages).to eq([ "Web isn't exposed" ])
    allow(Generated::AccessFile).to receive(:new).and_wrap_original { |original, **kwargs| original.call(**kwargs.merge(state: base)) }
    expect(request("expose", name: "x", ports: "1", protocol: "TCP").tap(&:validate).errors.full_messages).to eq([ "That changes nothing." ])
    fleet.update!(dns_name: nil)
    expect(request("expose").refusal).to eq("fleet has no DNS record yet: change its access once main is applied.")
  end

  it "refuses a retire while an access change is open, and flags a grant from a retired instance" do
    open = ChangeRequest.create!(project: "network", title: "x", kind: "access", state: "waiting_for_approval",
                                 files: [ { "access" => { "name" => "fleet", "state" => base } } ], **ChangeRequest.requested_by(operator))
    fleet.update!(address: "module.fleet")
    allow(ChangeRequest).to receive(:generated_values).and_return({ "name" => "fleet" })
    expect(RetireRequest.new(instance: fleet).refusal).to eq("fleet's access has a change waiting (##{open.id}): finish it first, so its rules go with it.")
    form = request("expose")
    expect(form.gone_source?({ "from" => "instance", "source" => "ghost" })).to be(true)
    expect(form.gone_source?({ "from" => "instance", "source" => "ci" })).to be(false)
    expect(form.gone_source?({ "from" => "network", "source" => "public" })).to be(false)
  end

  it "opens the access file's removal beside a retire" do
    merged(base)
    retire = RetireRequest.new(instance: fleet)
    allow(retire).to receive(:valid?).and_return(true)
    allow(retire).to receive(:reset_checks)
    fleet.update!(address: "module.fleet")
    expect { retire.submit!(actor: operator) }.to change { ChangeRequest.where(kind: "access").count }.by(1)
    expect(ChangeRequest.where(kind: "access").last).to have_attributes(files: [ { "delete" => "tf-config/projects/network/access_fleet.tf" } ], title: "Remove fleet's access (retired)")
  end

  it "refuses a change while the instance is moving into its tenant, and a grant from an instance that is (review of ACCESS-SEGMENTS part 3)" do
    generated(fleet, "protected")
    generated(ci, "public")
    move = ChangeRequest.create!(project: "fleet", title: "Move fleet", kind: "move", state: "waiting_for_approval", files: [ { "write" => ChangeRequest.generated_values(fleet).merge("network" => "tenant") } ],
                                 **ChangeRequest.requested_by(operator))
    expect(request("expose", name: "postgres", ports: "5432", protocol: "TCP").refusal).to eq("Change ##{move.id} moves fleet into its tenant: change its access once it's applied.")
    move.update!(state: "rejected")
    moving = ChangeRequest.create!(project: "platform", title: "Move ci", kind: "move", state: "waiting_for_approval", files: [ { "write" => ChangeRequest.generated_values(ci).merge("network" => "tenant") } ],
                                   **ChangeRequest.requested_by(operator))
    merged(base)
    form = request("grant", exposure: "postgres", from: "instance", source: "ci")
    expect(form.submit!(actor: operator)).to be_nil
    expect(form.errors[:base]).to eq([ "Ci is moving into its tenant (change ##{moving.id}), which leaves its legacy address: grant from it once it's applied" ])
  end
end
