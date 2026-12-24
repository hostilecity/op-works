require "rails_helper"

# What tenants' access files change elsewhere (ACCESS-PORTS): a retire takes its VM out of its tenant's rules, a move
# waits for them, a tenant named by rules isn't deleted, and a WAN port one forwards isn't taken twice.
RSpec.describe "Tenants' access files elsewhere" do
  let(:operator) { create(:operator) }
  let!(:shadetree) { new_tenant!("shadetree", root_written: true) }
  let!(:fleet) { new_tenant!("fleet", posture: "public") }
  let!(:stg) { placed_vm!("shadetree", "stg-shadetree") }
  let(:vms) do
    { "stg-shadetree" => { "host" => "stg-shadetree-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } },
      "prod-shadetree" => { "host" => "prod-shadetree-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } }
  end
  let(:only_stg) { { "id" => "r000001", "from" => "instance", "source" => "lb", "source_host" => "lb.hostilecity.net", "source_network" => "protected", "targets" => [ { "id" => "g000001", "vm" => "stg-shadetree", "port" => "https" } ] } }
  let(:both) { { "id" => "r000002", "from" => "tenant", "source" => "fleet", "targets" => [ { "id" => "t000001", "vm" => "stg-shadetree", "port" => "https" }, { "id" => "t000002", "vm" => "prod-shadetree", "port" => "https" } ] } }

  describe "a retire" do
    def retire = RetireRequest.new(instance: stg).tap { allow(_1).to receive(:generated?).and_return(true) }

    it "takes the VM out of its tenant's rules beside the retire, removing a rule left with no target" do
      tenant_file!("shadetree", { "vms" => vms, "rules" => [ only_stg, both ] })
      form = retire
      expect(form.rules_losing.map { _1["id"] }).to eq(%w[r000001 r000002])
      expect(form.rules_removed.map { _1["id"] }).to eq(%w[r000001])
      expect(form.refusal).to be_nil
      expect { form.submit!(actor: operator) }.to change(ChangeRequest, :count).by(2)
      change = ChangeRequest.where(kind: "access").last
      expect(change.title).to eq("Take stg-shadetree out of shadetree's rules (retired)")
      left = change.files.first.dig("tenant_access", "state")
      expect(left["rules"]).to eq([ both.merge("targets" => [ both["targets"].last ]) ])
      expect(left["vms"].keys).to eq([ "prod-shadetree" ])

      # Its change open: another retire waits, so the VM leaves the rules with it.
      expect(retire.refusal).to eq("stg-shadetree already has a change waiting (##{ChangeRequest.find_by(kind: 'retire').id}): finish it first.")
      ChangeRequest.find_by(kind: "retire").update!(state: "rejected")
      expect(retire.refusal).to eq("Tenant shadetree's rules have a change waiting (##{change.id}) that stg-shadetree is in: finish it first, so it leaves them with it.")
      # Failed, it keeps its rules: a new change of the file would drop them.
      change.failed!(from: "proposing", message: "git clone exited with status 128")
      expect(change.reload.replan?).to be(true)
      expect(retire.refusal).to start_with("Tenant shadetree's rules have a change waiting (##{change.id})")
      expect(RenameRequest.new(instance: placed_vm!("shadetree", "prod-shadetree"), name: "prod-2").send(:open_change)).to eq(change)
      expect(TenantAccessRequest.new(tenant: shadetree)).to be_joining
    end

    it "waits for an open migration of its tenant's files, which deletes the VM's own file too" do
      vm_file!("stg-shadetree", { "network" => "tenant", "tenant" => "shadetree", "host" => "stg-shadetree-vm.hostilecity.net", "exposures" => {}, "grants" => [],
                                  "egress" => [ { "id" => "e000001", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP" } ] })
      change = AccessMigration.new(tenant: shadetree).submit!(actor: operator)
      expect(retire.refusal).to eq("Change ##{change.id} moves tenant shadetree's rules into its own file: retire stg-shadetree once it's applied.")
    end

    it "deletes the tenant's file when its last rule goes, and opens nothing for a VM no rule targets" do
      tenant_file!("shadetree", { "vms" => vms.slice("stg-shadetree"), "rules" => [ only_stg ] })
      retire.submit!(actor: operator)
      expect(ChangeRequest.where(kind: "access").last.files).to eq([ { "delete" => "tf-config/projects/network/access_tenant_shadetree.tf" } ])

      lone = placed_vm!("shadetree", "lone")
      form = RetireRequest.new(instance: lone).tap { allow(_1).to receive(:generated?).and_return(true) }
      expect(form.rules_losing).to eq([])
      expect { form.submit!(actor: operator) }.to change { ChangeRequest.where(kind: "access").count }.by(0)
      expect(RetireRequest.new(instance: legacy_vm!("lb")).rules_losing).to eq([])
    end
  end

  it "still deletes a legacy VM's own access file beside its retire" do
    lb = legacy_vm!("lb")
    vm_file!("lb", { "network" => "protected", "host" => "lb.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => [ { "id" => "e000001", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP" } ] })
    RetireRequest.new(instance: lb).tap { allow(_1).to receive(:generated?).and_return(true) }.submit!(actor: operator)
    expect(ChangeRequest.where(kind: "access").last).to have_attributes(files: [ { "delete" => "tf-config/projects/network/access_lb.tf" } ], title: "Remove lb's access (retired)")
  end

  it "removes a retired VM's exposed ports once its retire is applied" do
    exposed!(stg, "https")
    change = ChangeRequest.create!(root: "shadetree", title: "Retire", kind: "retire", state: "applied", files: [ { "delete" => "tf-config/tenants/shadetree/instance_stg-shadetree.tf" } ],
                                   **ChangeRequest.requested_by(operator))
    log = double("log", console: nil)
    job = Runs::ApplyJob.new
    job.send(:exposures_retired, change, log)
    expect(stg.port_exposures.reload).to be_empty
    expect(log).to have_received(:console).with("stg-shadetree's exposed port is removed with it.")
    exposed!(stg, "a")
    exposed!(stg, "b")
    job.send(:exposures_retired, change, log)
    expect(log).to have_received(:console).with("stg-shadetree's 2 exposed ports are removed with it.")
    job.send(:exposures_retired, change, log) # none left: nothing said
    job.send(:exposures_retired, change.tap { _1.state = "failed" }, log)
    expect(log).to have_received(:console).twice

    # The change beside the retire, taking it out of its tenant's rules, not applied yet: the run says so.
    beside = ChangeRequest.create!(root: "network", title: "Take stg-shadetree out of shadetree's rules (retired)", kind: "access", state: "waiting_for_approval",
                                   files: [ { "delete" => "tf-config/projects/network/access_tenant_shadetree.tf" } ], **ChangeRequest.requested_by(operator))
    job.send(:exposures_retired, change.tap { _1.state = "applied" }, log)
    expect(log).to have_received(:console).with("Warning: change ##{beside.id}, which takes stg-shadetree out of its tenant's rules, isn't applied yet (waiting for approval): " \
                                                "until it is, those rules still name stg-shadetree. Approve it, or Plan again it from its page.")
    beside.update!(state: "applied")
    job.send(:exposures_retired, change, log)
    expect(log).to have_received(:console).exactly(3).times
  end

  describe "a move" do
    it "waits for the rules that target the VM, and for rules from it" do
      tenant_file!("shadetree", { "vms" => vms, "rules" => [ only_stg, both ] })
      form = MoveRequest.new(instance: stg)
      expect(form.rules_on_it.map { _1["id"] }).to eq(%w[r000001 r000002])
      expect(form.send(:blocked_by_rules).message).to eq("Lb's rule and tenant fleet's rule target stg-shadetree: take it out of them on its tenant's Access tab, then move it.")
      tenant_file!("shadetree", { "vms" => vms, "rules" => [ both ] })
      expect(MoveRequest.new(instance: stg).send(:blocked_by_rules).message).to eq("Tenant fleet's rule targets stg-shadetree: take it out of that rule on its tenant's Access tab, then move it.")
      expect(MoveRequest.new(instance: legacy_vm!("ci")).rules_on_it).to eq([])

      tenant_file!("shadetree", { "vms" => vms, "rules" => [ only_stg ] })
      lb = legacy_vm!("lb")
      expect(MoveRequest.new(instance: lb).send(:blocked_by_source).message).to start_with("lb is the source of grants on tenant shadetree's rules, rules that match its current address")
      expect(MoveRequest.new(instance: placed_vm!("fleet", "fleet-api")).grants_from_source).to eq([])
      tenant_file!("shadetree", { "vms" => vms, "rules" => [ both ] })
      expect(MoveRequest.new(instance: placed_vm!("fleet", "fleet-db")).grants_from_source).to eq([ "tenant shadetree's rules" ])
    end

    it "can't carry a VM's own access file into a tenant whose rules are in its file" do
      lb = legacy_vm!("lb")
      vm_file!("lb", { "network" => "protected", "host" => "lb.hostilecity.net", "exposures" => {}, "grants" => [], "egress" => [ { "id" => "e000001", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP" } ] })
      form = MoveRequest.new(instance: lb, target: "shadetree")
      expect(form.send(:blocked_by_target_rules)).to be_nil
      tenant_file!("shadetree", { "egress" => [ { "id" => "e000002", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP" } ] })
      expect(MoveRequest.new(instance: lb, target: "shadetree").send(:blocked_by_target_rules).message)
        .to eq("lb has an access file of its own, which a move into tenant shadetree, whose rules are in the tenant's file, can't carry yet.")
    end
  end

  it "doesn't delete a tenant whose file has rules left, or whose rules other tenants' files hold" do
    tenant_file!("shadetree", { "vms" => vms, "rules" => [ both ] })
    expect(TenantDeletion.new(tenant: fleet).send(:naming)).to eq([ "tenant shadetree" ])
    expect(TenantDeletion.new(tenant: shadetree).send(:naming)).to eq([ "tenant shadetree" ])
    expect(TenantDeletion.new(tenant: new_tenant!("web")).send(:naming)).to eq([])
  end

  it "counts a tenant's rules and the rules from it on its Access signal" do
    tenant_file!("fleet", { "vms" => { "fleet-api" => { "host" => "fleet-api-vm.hostilecity.net", "ports" => { "https" => { "ports" => [ "443" ], "protocol" => "TCP" } } } },
                            "rules" => [ { "id" => "r000003", "from" => "tenant", "source" => "shadetree", "targets" => [ { "id" => "t000003", "vm" => "fleet-api", "port" => "https" } ] } ] })
    tenant_file!("shadetree", { "vms" => vms, "rules" => [ both ], "egress" => [ { "id" => "e000001", "alias" => "Sentry", "ports" => "443", "protocol" => "TCP" } ] })
    access = TenantAccess.new(tenant: shadetree, instances: [ stg ])
    expect([ access.grants_in, access.grants_out ]).to eq([ 2, 2 ])
    legacy = TenantAccess.new(tenant: Tenant.find_by!(key: "legacy/fleet"), instances: [])
    expect([ legacy.grants_in, legacy.grants_out ]).to eq([ 0, 0 ])
  end
end
