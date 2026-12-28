require "rails_helper"

# What the console wrote for the tenants there were when a tenant first could have rails (TENANT-RAILS, ADR 0026): main's own
# files of 2026-12-28, copied. Each is still written byte for byte, so no root's plan has anything new to read.
RSpec.describe "the files of tenants with one rail" do
  let(:folder) { file_fixture("one_rail") }

  # A generated file's values, read back: its objects and lists as JSON has them. What is in quotes is kept as it is.
  def values(text)
    said = text.gsub(/"(?:[^"\\]|\\.)*"|\n|([\w-]+)(?= +=)| +=|#.*/) do |found|
      next %("#{$1}") if $1
      next found.gsub("$${", "${").gsub("%%{", "%{") if found.start_with?('"')

      { "\n" => "\n", "=" => ":" }.fetch(found.strip.presence || "\n", "")
    end
    JSON.parse(said.gsub(/([\]}"\w])\n+(?=\s*")/, "\\1,\n").gsub(/,(?=\s*[\]}])/, ""))
  end

  def tenants_on_main = values(folder.join("tenants.tfvars").read[/^tenants = (\{.*^\})/m, 1])

  before do
    tenants_on_main.each do |name, said|
      new_tenant!(name, posture: said["posture"], vlan_id: said["vlan"], subnet: said["subnet"], interface_identifier: said["interface"])
    end
  end

  it "writes the tenants file as it is, from the tenants, from a change recorded before, and from a console that knows no rails" do
    file = folder.join("tenants.tfvars").read
    expect(tenants_on_main.size).to be > 5
    expect(Generated::TenantsFile.for(Tenant.all).content).to eq(file)
    recorded = JSON.parse(Tenant.file_entries.to_json)
    expect(recorded.flat_map(&:keys).uniq).to eq(%w[tenant name posture vlan subnet gateway pool parent vswitch interface])
    expect(Generated::TenantsFile.new(entries: recorded.map(&:symbolize_keys)).content).to eq(file)
  end

  it "writes each tenant's rules as they are" do
    files = folder.glob("access_tenant_*.tf")
    expect(files.size).to be > 3
    files.each do |file|
      text = file.read
      vms, rules, egress = %w[vms rules egress].map { |name| values(text[/^  #{name} = (\{\}|\[\]|[\[{]\n.*?^  [\]}])/m, 1]) }
      state = { "tenant" => text[/^  tenant +="? *"([^"]+)"/, 1], "vms" => vms.transform_values { |vm| vm.merge("ports" => vm["ports"].transform_values { _1.slice("ports", "protocol") }) },
                "rules" => rules.map { _1.merge("reason" => _1["note"]) }, "egress" => egress.map { _1.merge("reason" => _1["note"]) } }
      expect(Generated::TenantAccessFile.new(tenant: state["tenant"], state:).content).to eq(text), file.basename.to_s
    end
  end

  it "knows each tenant's network by the name it has, in OPNsense and in the state" do
    tenants_on_main.each do |name, said|
      rail = Tenant.find_by!(key: name).rail
      expect(rail).to have_attributes(key: name, interface_name: said["name"], alias_name: "opw_#{said['name']}", cidr: said["subnet"], gateway_cidr: "#{said['gateway']}/28", interface_identifier: said["interface"])
    end
  end
end
