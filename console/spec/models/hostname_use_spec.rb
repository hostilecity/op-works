require "rails_helper"

# Who has a full DNS name (HOSTNAME-FIELD): an instance and a public hostname can't have the same.
RSpec.describe HostnameUse do
  let(:operator) { create(:operator) }

  before { new_tenant!("shop", root_written: true) }

  def change!(kind, *files, **more) = ChangeRequest.create!(root: "shop", kind:, title: kind, files:, **ChangeRequest.requested_by(operator), **more)

  def said(use) = use && [ use.words, use.fix ]

  it "finds the instance that has it, one requested with or without -vm, and one a rename holds" do
    web = rename_instance!
    expect(said(described_class.of_instance("web-1-vm.example.net"))).to eq([ "web-1-vm.example.net is web-1's DNS name", web ])
    expect(described_class.of_instance("web-1.example.net")).to be_nil

    before, after = change!("request", { "write" => rename_values("db-1") }), change!("request", { "write" => rename_values("app-1", dns_name: "app-1") })
    expect(said(described_class.of_instance("db-1-vm.example.net"))).to eq([ "db-1-vm.example.net is db-1's DNS name, in change ##{before.id}", before ])
    expect(said(described_class.of_instance("app-1.example.net"))).to eq([ "app-1.example.net is app-1's DNS name, in change ##{after.id}", after ])
    [ before, after ].each { _1.update_columns(state: "rejected") }
    expect(described_class.of_instance("app-1.example.net")).to be_nil

    vm_access!
    rename = rename_change!(web, name: "store-1", dns_label: "store")
    expect(said(described_class.of_instance("store.example.net"))).to eq([ "store.example.net is part of change ##{rename.id}", rename ])
  end

  it "finds a public hostname on main and in a change that isn't done: a route, or what a service is opened at" do
    edge = rename_instance!("edge-1")
    services!("shop", "edge-1", tunnel_services(route("app.example.net", "web-1")))
    services!("shop", "stats-1", { "plausible" => { "hostname" => "stats.example.net" }, "docker" => {} })
    expect(said(described_class.published("app.example.net"))).to eq([ "app.example.net is a public hostname on edge-1", edge ])
    expect(said(described_class.published("stats.example.net"))).to eq([ "stats.example.net is plausible's public hostname on stats-1", nil ])
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "c" * 40)
    expect(described_class.published("stats.example.net").words).to eq("stats.example.net is Plausible's public hostname on stats-1")
    expect(described_class.published("web-1")).to be_nil

    change = change!("services", { "services" => { "name" => "edge-1", "services" => tunnel_services(route("new.example.net", "web-1")) } }, target_path: "tf-config/tenants/shop/instance_edge-1.services.yml")
    expect(said(described_class.published("new.example.net"))).to eq([ "new.example.net is a public hostname in change ##{change.id}", change ])
    expect(described_class.published("new.example.net", except: change.id)).to be_nil
    allow(StoredCatalog).to receive(:catalog).and_raise(ServiceCatalog::Invalid)
    expect(described_class.published("stats.example.net").words).to start_with("stats.example.net is plausible's")
  end

  describe "a change's names, asked again before it goes on" do
    before { StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "c" * 40) }

    def request!(name, tenant: "shop", **more) = ChangeRequest.create!(root: tenant, kind: "request", title: "Request #{name}", files: [ { "write" => rename_values(name, dns_name: name) } ], **ChangeRequest.requested_by(operator), **more)

    it "refuses a request whose name another took while it was failed, whatever its tenant, and not one that still has it" do
      new_tenant!("edge", root_written: true, vlan_id: 2802, subnet: "10.28.192.16/28")
      first = request!("app-1")
      expect(described_class.refusal(first)).to be_nil
      first.update_columns(state: "failed", replan_head_sha: "b" * 40, pr_number: 7)
      second = request!("app-1", tenant: "edge")
      expect(described_class.refusal(first)).to eq("app-1 is used by change ##{second.id} now")
      expect(described_class.refusal(second)).to be_nil
      expect { expect(first.plan_again!(actor: operator)).to be(false) }.not_to change(Run, :count)
      second.update_columns(state: "rejected")
      Instance.create!(tenant: "edge", name: "app-1", address: "module.app-1", in_git: true, in_state: true, dns_name: "other.example.net")
      expect(described_class.refusal(first)).to eq("app-1 is an instance in edge now")
      first.update_columns(merge_sha: "c" * 40)
      expect(described_class.refusal(first)).to be_nil # main has it
    end

    it "is asked under the request lock, so no other request takes the name in between" do
      failed = request!("app-1", state: "failed", replan_head_sha: "b" * 40, pr_number: 7)
      allow(RequestLock).to receive(:take).and_wrap_original do |take|
        take.call
        rename_instance!.update!(dns_name: "app-1.example.net") # what the one that had the lock left
      end
      expect { expect(failed.plan_again!(actor: operator)).to be(false) }.not_to change(Run, :count)
      expect(RequestLock).to have_received(:take).once
      expect(failed.reload).to be_failed
    end

    it "refuses a request whose hostname is a public one or another instance's by now" do
      failed = request!("app-1", state: "failed")
      taken = change!("services", { "services" => { "name" => "edge-1", "services" => tunnel_services(route("app-1.example.net", "web-1")) } }, target_path: "tf-config/tenants/shop/instance_edge-1.services.yml")
      expect(described_class.refusal(failed)).to eq("app-1.example.net is a public hostname in change ##{taken.id}")
      taken.update_columns(state: "rejected")
      expect(described_class.refusal(failed)).to be_nil
      rename_instance!.update!(dns_name: "app-1.example.net")
      expect(described_class.refusal(failed)).to eq("app-1.example.net is web-1's DNS name")
    end

    it "refuses a new public hostname that is an instance's by now, and not one main has already" do
      change = change!("services", { "services" => { "name" => "edge-1", "services" => tunnel_services(route("app.example.net", "web-1")) } }, target_path: "tf-config/tenants/shop/instance_edge-1.services.yml")
      expect(described_class.refusal(change)).to be_nil
      rename_instance!.update!(dns_name: "app.example.net")
      expect(described_class.refusal(change)).to eq("app.example.net is web-1's DNS name")
      services!("shop", "edge-1", tunnel_services(route("app.example.net", "web-1")))
      expect(described_class.refusal(change)).to be_nil
      expect(described_class.refusal(change!("retire", { "delete" => "tf-config/tenants/shop/instance_x-1.tf" }))).to be_nil
    end
  end
end
