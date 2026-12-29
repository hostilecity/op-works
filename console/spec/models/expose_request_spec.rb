require "rails_helper"

# A VM's exposed ports (ACCESS-PORTS, FR-6.2): saved or removed at once in the console's database, audited, with no
# approval and no firewall change; a port a rule targets can't be removed.
RSpec.describe ExposeRequest do
  let(:operator) { create(:operator) }
  let!(:shadetree) { new_tenant!("shadetree") }
  let!(:stg) { placed_vm!("shadetree", "stg-shadetree") }

  def request(operation, params = {}, instance: stg) = described_class.new(instance:, operation:, params:)

  it "exposes a port at once, audited, opening no change" do
    exposure = nil
    expect { exposure = request("expose", { name: "postgres", ports: "5432", protocol: "TCP" }).submit!(actor: operator) }.not_to change(ChangeRequest, :count)
    expect(exposure).to have_attributes(name: "postgres", ports: [ "5432" ], protocol: "TCP", label: "5432/tcp", spec: { "ports" => [ "5432" ], "protocol" => "TCP" },
                                        audit_label: "postgres on stg-shadetree")
    expect(AuditEvent.last).to have_attributes(action: "exposure.added", target_label: "postgres on stg-shadetree", changeset: { "name" => "postgres", "ports" => "5432/tcp" })
    range = request("expose", { name: "app", ports: "8000-8010, 9000", protocol: "TCP/UDP" }).submit!(actor: operator)
    expect(range.label).to eq("8000-8010, 9000/tcp/udp")
    expect(Audit::Actions.label("exposure.removed")).to eq("Port no longer exposed")
  end

  it "takes a preset's name, port and protocol from the preset, and what was typed only for Custom" do
    typed = { name: "Web", ports: "8443", protocol: "UDP" }
    expect(request("expose", typed.merge(preset: "https")).submit!(actor: operator)).to have_attributes(name: "https", label: "443/tcp")
    expect(request("expose", { preset: "ssh" }).submit!(actor: operator)).to have_attributes(name: "ssh", label: "22/tcp")
    [ "custom", "moon", "", nil ].each { |preset| expect(request("expose", typed.merge(preset:, name: "web")).params).to include("name" => "web", "ports" => "8443", "protocol" => "UDP") }
    expect(request("remove", { name: "ssh", preset: "https" }).params["name"]).to eq("ssh")
  end

  it "says what to do where a preset's name is another port's" do
    exposed!(stg, "https", "8443")
    refused = request("expose", { preset: "https" })
    expect(refused.submit!(actor: operator)).to be_nil
    expect(refused.errors.full_messages).to eq([ "stg-shadetree exposes something as https already. Choose Custom and give it another name." ])
  end

  it "refuses a name taken, bad ports or a protocol it doesn't know" do
    exposed!(stg, "https")
    taken = request("expose", { name: "https", ports: "8443", protocol: "TCP" })
    expect(taken.submit!(actor: operator)).to be_nil
    expect(taken.errors.full_messages).to eq([ "Name is exposed already on this instance" ])
    expect(request("expose", { name: "Web", ports: "0", protocol: "ICMP" }).tap(&:valid?).errors.full_messages)
      .to eq([ "Name must be lowercase letters, digits and -, starting with a letter, 31 at most", "Protocol is not included in the list", "Ports must be ports or ranges, such as 5432 or 8000-8010" ])
    expect(request("expose", { name: "web", ports: "9000-8000", protocol: "TCP" }).tap(&:valid?).errors.full_messages).to eq([ "Ports must be ports or ranges, such as 5432 or 8000-8010" ])
    expect(request("moon").tap(&:valid?).errors.full_messages).to eq([ "Choose what to change." ])
  end

  it "says so when another request exposed the same name just now" do
    form = request("expose", { name: "https", ports: "443", protocol: "TCP" })
    expect(form).to be_valid
    allow(stg.port_exposures).to receive(:create!).and_raise(ActiveRecord::RecordNotUnique)
    allow(form).to receive(:valid?).and_return(true)
    allow(form.instance).to receive(:port_exposures).and_return(stg.port_exposures)
    expect(form.submit!(actor: operator)).to be_nil
    expect(form.errors.full_messages).to eq([ "https was exposed on stg-shadetree just now." ])
  end

  it "removes a port no rule targets at once, and refuses one a rule targets, naming each rule" do
    exposed!(stg, "postgres", "5432")
    exposed!(stg, "https")
    expect { request("remove", { name: "postgres" }).submit!(actor: operator) }.to change { stg.port_exposures.count }.by(-1)
    expect(AuditEvent.last).to have_attributes(action: "exposure.removed", changeset: { "name" => "postgres", "ports" => "5432/tcp" })

    rules = [ { "id" => "r000001", "from" => "instance", "source" => "lb", "source_host" => "lb.hostilecity.net", "source_network" => "protected", "targets" => [ { "id" => "g000001", "vm" => "stg-shadetree", "port" => "https" } ] },
              { "id" => "r000002", "from" => "tenant", "source" => "fleet", "targets" => [ { "id" => "t000001", "vm" => "stg-shadetree", "port" => "https" } ] } ]
    tenant_file!("shadetree", { "vms" => { "stg-shadetree" => { "host" => "stg-shadetree-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } }, "rules" => rules })
    refused = request("remove", { name: "https" })
    expect(refused.submit!(actor: operator)).to be_nil
    expect(refused.errors.full_messages).to eq([ "Lb's rule and tenant fleet's rule use this port. Remove it from the rules first." ])
    tenant_file!("shadetree", { "vms" => { "stg-shadetree" => { "host" => "stg-shadetree-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } }, "rules" => [ rules.last ] })
    expect(request("remove", { name: "https" }).tap(&:valid?).errors.full_messages).to eq([ "Tenant fleet's rule uses this port. Remove it from the rule first." ])
    expect(request("remove", { name: "ghost" }).tap(&:valid?).errors.full_messages).to eq([ "stg-shadetree doesn't expose ghost." ])
  end

  it "refuses removing a port the VM's own access file still grants on, before its tenant's migration" do
    exposed!(stg, "https")
    vm_file!("stg-shadetree", { "network" => "tenant", "tenant" => "shadetree", "host" => "stg-shadetree-vm.hostilecity.net", "exposures" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } },
                                "grants" => [ { "id" => "g000001", "exposure" => "https", "from" => "network", "source" => "public" } ], "egress" => [] })
    expect(request("remove", { name: "https" }).tap(&:valid?).errors.full_messages)
      .to eq([ "stg-shadetree's own access file still uses https: move its tenant's rules into the tenant's file first." ])
  end

  it "is read-only for a VM on a legacy /24, and for one retired" do
    lb = legacy_vm!("lb")
    expect(request("expose", { name: "https", ports: "443", protocol: "TCP" }, instance: lb).refusal).to eq("lb is on a legacy /24: read-only.")
    expect(described_class.new(instance: lb).rules_using("https")).to eq([])
    stg.update!(removed_at: Time.current)
    expect(request("expose").refusal).to eq("stg-shadetree was retired.")
    expect(request("expose").submit!(actor: operator)).to be_nil
  end
end
