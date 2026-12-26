require "rails_helper"

# Settings → Sizes and capacity (P2-SIZES, FR-2.1; mockup sizes.html): the host's totals and the size catalog.
RSpec.describe "Sizes and capacity", :signed_in, type: :request do
  let!(:totp_secret) { enrol_second_factor(operator).first }

  def page = Nokogiri::HTML(response.body)

  def rows = page.css(".tn.c-sz").map { |row| row.css("strong, .n").map { _1.text.squish } }

  def set_totals(vcpus: 16, memory_gb: 32, disk_gb: 500, code: totp_code(totp_secret))
    patch host_capacity_path, params: { host_capacity: { vcpus:, memory_gb:, disk_gb: }, second_factor_code: code }
  end

  def instance(name, **attributes)
    Instance.create!(tenant: "legacy/fleet", name:, address: "module.#{name}", in_git: true, in_state: true, num_cpus: 2, memory_mb: 4096, disk_gb: 40, **attributes)
  end

  it "says requests are refused until the totals are set, and sets them with a code, audited with old and new values" do
    get sizes_path
    expect(page.text).to include("No host totals yet", "Requests are refused until they are set", "No sizes yet")
    expect(page.css("nav[aria-label=Settings] a[aria-current=page]").map(&:text)).to eq([ "Sizes and capacity" ])
    expect(page.css("h1").map(&:text)).to eq([ "Settings" ])
    set_totals
    expect(response).to redirect_to(sizes_path)
    expect(flash[:notice]).to eq("Saved the host's totals.")
    expect(HostCapacity.current).to have_attributes(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: operator.email)
    event = AuditEvent.find_by!(action: "host_capacity.changed")
    expect(event.changeset).to eq("vcpus" => [ nil, 16 ], "memory_gb" => [ nil, 32 ], "disk_gb" => [ nil, 500 ])
    set_totals(memory_gb: 64)
    expect(AuditEvent.where(action: "host_capacity.changed").last.changeset).to eq("memory_gb" => [ 32, 64 ])
    expect(HostCapacity.count).to eq(1)
    set_totals(memory_gb: 64)
    expect(flash[:notice]).to eq("Nothing changed.")
    expect(AuditEvent.where(action: "host_capacity.changed").count).to eq(2)
  end

  it "asks for a code without a script too, carrying the totals typed" do
    get sizes_path
    expect_second_factor_form(page.at_css("form[data-second-factor]"), "change the host's totals", fill: { "host_capacity[vcpus]" => "16", "host_capacity[memory_gb]" => "32", "host_capacity[disk_gb]" => "500" })
    expect(HostCapacity.count).to eq(0)
  end

  it "refuses totals without a valid code, and says which total is wrong, saving nothing" do
    set_totals(code: "000000")
    expect(response).to have_http_status(:forbidden)
    expect(HostCapacity.count).to eq(0)
    set_totals(vcpus: 0, disk_gb: "lots")
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.text).to include("Nothing was saved. 2 fields to fix below.", "vCPU you allow to be reserved must be a whole number from 1 to 4,096",
                                 "Disk (datastore) must be a whole number from 1 to 1,048,576")
    expect(page.at_css("#host_capacity_memory_gb")["value"]).to eq("32")
    expect(HostCapacity.count).to eq(0)
    patch host_capacity_path, params: { host_capacity: "x", second_factor_code: totp_code(totp_secret, offset: 1) }
    expect(response).to have_http_status(:unprocessable_content)
  end

  it "shows what every current instance reserves against the totals, running, stopped or not created yet" do
    instance("a")
    instance("b", power_state: "off")
    instance("c", in_state: false, num_cpus: 4, memory_mb: 8192, disk_gb: 80)
    instance("gone", removed_at: Time.current)
    set_totals(vcpus: 10, memory_gb: 20, disk_gb: 200)
    get sizes_path
    meters = page.css("[role=meter]").to_h { [ _1["aria-label"], [ _1["aria-valuenow"], _1["aria-valuetext"] ] ] }
    expect(meters).to eq("vCPU reserved" => [ "80", "8 of 10, 80%" ], "Memory reserved" => [ "80", "16 of 20 GB, 80%" ], "Disk reserved" => [ "80", "160 of 200 GB, 80%" ])
    expect(page.text).to include("Reserved by 3 instances, running or stopped. ", "Set by #{operator.email}")
    instance("d", num_cpus: 1, memory_mb: 1024, disk_gb: 10) # past 80% of vCPU: said in words, not only in amber
    get root_path
    expect(page.css("[role=meter]").size).to eq(3)
    expect(page.at_css("[aria-label='vCPU reserved']")["aria-valuetext"]).to eq("9 of 10, 90%, past the 80% warning")
    expect(page.at_css("a[href='#{sizes_path}']").text).to eq("Details")
    Volume.create!(tenant: "legacy/fleet", name: "data", address: "vsphere_virtual_disk.a_data", path: "volumes/a/data.vmdk", declared_gb: 20, recorded_gb: 20, observed_at: Time.current)
    [ root_path, sizes_path ].each do |path| # volumes count too (QA-VOLUME-CAPACITY)
      get path
      expect(page.at_css("[aria-label='Disk reserved']")["aria-valuetext"]).to eq("190 of 200 GB, 95%, past the 80% warning"), path
    end
    expect(page.text).to include("Reserved by 4 instances, running or stopped, and 1 volume.")
  end

  it "adds, edits in place and removes sizes, each audited, refusing a used name or a bad number beside the field" do
    post instance_types_path, params: { instance_type: { name: "  Small ", vcpus: 1, memory_gb: 2, disk_gb: 40 } }
    expect(flash[:notice]).to eq("Added Small.")
    post instance_types_path, params: { instance_type: { name: "Large", vcpus: 4, memory_gb: 8, disk_gb: 80 } }
    get sizes_path
    expect(rows).to eq([ [ "Small", "1 vCPU", "2 GB memory", "40 GB disk" ], [ "Large", "4 vCPU", "8 GB memory", "80 GB disk" ] ])
    post instance_types_path, params: { instance_type: { name: "SMALL", vcpus: 0, memory_gb: 2, disk_gb: 40 } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.text).to include("Name is already used", "vCPU must be a whole number from 1 to 256")
    expect(page.at_css("#new_instance_type_name")["value"]).to eq("SMALL")
    small = InstanceType.find_by!(name: "Small")
    get sizes_path(edit: small.id)
    expect(page.at_css("#edit_instance_type_memory_gb")["value"]).to eq("2")
    expect(page.at_css("form#edit_instance_type")["action"]).to eq(instance_type_path(small))
    patch instance_type_path(small), params: { instance_type: { memory_gb: 3 } }
    expect(flash[:notice]).to eq("Saved Small.")
    patch instance_type_path(small), params: { instance_type: { memory_gb: 3 } }
    expect(flash[:notice]).to eq("Nothing changed.")
    patch instance_type_path(small), params: { instance_type: { disk_gb: -1 } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#edit_instance_type_disk_gb")["value"]).to eq("-1")
    expect(page.text).to include("Default disk (GB) must be a whole number from 1 to 65,536")
    delete instance_type_path(small)
    expect(flash[:notice]).to eq("Removed Small. No instance changed.")
    expect(AuditEvent.order(:id).where("action LIKE 'instance_type.%'").map { [ _1.action, _1.target_label, _1.changeset ] }).to eq([
      [ "instance_type.added", "Small", { "name" => [ nil, "Small" ], "vcpus" => [ nil, 1 ], "memory_gb" => [ nil, 2 ], "disk_gb" => [ nil, 40 ] } ],
      [ "instance_type.added", "Large", { "name" => [ nil, "Large" ], "vcpus" => [ nil, 4 ], "memory_gb" => [ nil, 8 ], "disk_gb" => [ nil, 80 ] } ],
      [ "instance_type.changed", "Small", { "memory_gb" => [ 2, 3 ] } ],
      [ "instance_type.removed", "Small", { "name" => [ "Small", nil ], "vcpus" => [ 1, nil ], "memory_gb" => [ 3, nil ], "disk_gb" => [ 40, nil ] } ]
    ])
    post instance_types_path, params: { instance_type: "x" }
    expect(response).to have_http_status(:unprocessable_content)
    get sizes_path(edit: [ "1" ])
    expect(page.css("form#edit_instance_type")).to be_empty
  end

  it "refuses a fraction rather than calling it unchanged, and names each row's inputs for screen readers (review R86-5, R86-8)" do
    small = InstanceType.add!({ name: "Small", vcpus: 1, memory_gb: 2, disk_gb: 40 }, actor: operator)
    patch instance_type_path(small), params: { instance_type: { memory_gb: "2.9" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(page.at_css("#edit_instance_type_memory_gb")["aria-describedby"]).to eq("edit_instance_type_memory_gb_error")
    expect(page.at_css("#edit_instance_type_memory_gb_error").text).to include("Memory (GB) must be a whole number")
    expect(page.at_css("#edit_instance_type_name")["aria-label"]).to eq("Name of Small")
    expect(page.at_css("#new_instance_type_vcpus")["aria-label"]).to eq("New size: vCPU")
    set_totals
    set_totals(memory_gb: "32.5")
    expect(response).to have_http_status(:unprocessable_content)
    expect(HostCapacity.current.memory_gb).to eq(32)
  end
end
