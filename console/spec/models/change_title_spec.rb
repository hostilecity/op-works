require "rails_helper"

# A change's title in plain words and its three forms (CHANGE-PAGE), from its kind, its files and its stored title.
RSpec.describe ChangeTitle do
  def forms(kind, title: "", files: [ {} ], root: "legacy/fleet", name: "web-1", **rest)
    change = ChangeRequest.new(kind:, title:, files:, root:, target_path: "tf-config/projects/fleet/instance_#{name}.tf", **rest)
    described_class.new(change).then { [ _1.now, _1.doing, _1.done ] }
  end

  def now(...) = forms(...).first

  it "says what will happen, what is happening and what happened" do
    expect(forms("request")).to eq([ "Create web-1", "Creating web-1", "Created web-1" ])
    expect(forms("resize", title: "Resize web-1 in fleet to 2 vCPU")).to eq([ "Resize web-1", "Resizing web-1", "Resized web-1" ])
    expect(forms("resize", title: "Grow web-1's system disk in fleet to 60 GB")).to eq([ "Grow web-1's system disk", "Growing web-1's system disk", "Grew web-1's system disk" ])
    expect(forms("retire").last).to eq("Retired web-1")
    expect(forms("rebuild")).to eq([ "Rebuild web-1", "Rebuilding web-1", "Rebuilt web-1" ])
    expect(forms("access", title: "Allow lab into app; remove web's rule in app")).to eq([ "Allow lab into app; remove web's rule in app", "Allowing lab into app; removing web's rule in app", "Allowed lab into app; removed web's rule in app" ])
    expect(forms("access", title: "Vet the rules")).to eq([ "Vet the rules" ] * 3)
  end

  it "says volume in a volume's title" do
    write = [ { "write" => {} } ]
    expect(now("volume_add", title: "Add volume data (50 GB) to web-1 in fleet")).to eq("Add volume data to web-1")
    expect(now("volume_add")).to eq("Add a volume to web-1")
    expect(now("volume_attach", title: "Attach data to web-1 in fleet")).to eq("Attach volume data to web-1")
    expect(now("volume_attach")).to eq("Attach a volume to web-1")
    expect(now("volume_grow", volume_path: "volumes/web-1/data.vmdk", files: write)).to eq("Grow volume data on web-1")
    expect(now("volume_delete", volume_path: "volumes/web-1/data.vmdk")).to eq("Delete volume data")
  end

  it "says which service, route or rule from the stored title" do
    services = [ { "services" => {} } ]
    { "Install PostgreSQL on web-1 in fleet (Legacy)" => "Install PostgreSQL on web-1", "Change PostgreSQL's settings on web-1 in fleet (Legacy)" => "Change PostgreSQL on web-1", "Services on web-1 in fleet (Legacy): docker" => "Change services on web-1",
      "Backups on web-1 in fleet (Legacy): daily" => "Change backups on web-1", "Route app.example.net to web-1:3000 on lb's tunnel" => "Route app.example.net to web-1" }.each { |title, plain| expect(now("services", title:, files: services)).to eq(plain) }
    expect(now("services", files: [ { "services" => { "main" => true } } ])).to eq("Bring web-1's services up to date")
    expect(now("access", title: "Remove old-1's access (retired)")).to eq("Remove old-1's rules")
    expect(now("access", title: "Take old-1 out of app's rules (retired)")).to eq("Remove old-1's rules")
    expect(now("access_migrate", files: [ { "tenant_access" => { "tenant" => "app" } } ])).to eq("Move app's rules together")
    expect(now("access_list", title: "Save allow list office")).to eq("Save allow list office")
  end

  it "says each step of a tenant's life, and a move's" do
    { "create" => "Create tenant shop", "assign" => "Finish setting up shop", "drop" => "Remove shop's rules and addresses", "remove" => "Delete tenant shop" }.each do |step, plain|
      expect(now("tenant", files: [ { "tenants" => { "tenant" => "shop", "step" => step } } ])).to eq(plain)
    end
    expect(now("tenant", files: [ { "tenant_root" => { "tenant" => "shop" } } ])).to eq("Prepare shop for instances")
    expect(now("tenant_root")).to eq("Delete tenant fleet (Legacy)")
    expect(now("move", root: "shop")).to eq("Move web-1 to shop")
    renamed = { renamed_from: "web-1", rename_facts: { "dns" => %w[web-1-vm.example.net store.example.net] } }
    expect(forms("rename", name: "shop-1", **renamed)).to eq([ "Rename web-1 to shop-1", "Renaming web-1 to shop-1", "Renamed web-1 to shop-1" ])
    expect(forms("rename", **renamed)).to eq([ "Change web-1's DNS name to store.example.net", "Changing web-1's DNS name to store.example.net", "Changed web-1's DNS name to store.example.net" ])
    expect(forms("tidy").last).to eq("Tidied up after moving web-1")
    expect(now("revert")).to eq("Undo moving web-1")
  end
end
