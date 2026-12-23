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
end
