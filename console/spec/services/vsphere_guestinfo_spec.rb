require "rails_helper"

# Reading the test VM's guestinfo over the vSphere API (P3-GATES, ADR 0014).
RSpec.describe VsphereGuestinfo do
  let(:sdk) { "https://esxi.lan/sdk" }
  let(:reader) { described_class.new(settings: { "server" => "esxi.lan", "user" => "svc-console", "certificate_sha256" => nil }, password: "pw-<&>") }

  def envelope(body) = %(<?xml version="1.0"?><soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/"><soapenv:Body>#{body}</soapenv:Body></soapenv:Envelope>)

  def soap(action, status: 200, body: envelope(""), headers: {})
    stub_request(:post, sdk).with(body: /<vim25:#{action}>/).to_return(status:, body:, headers: { "Content-Type" => "text/xml" }.merge(headers))
  end

  before do
    soap("RetrieveServiceContent", body: envelope(%(<RetrieveServiceContentResponse xmlns="urn:vim25"><returnval><sessionManager type="SessionManager">ha-sessionmgr</sessionManager><searchIndex type="SearchIndex">ha-searchindex</searchIndex><propertyCollector type="PropertyCollector">ha-property-collector</propertyCollector></returnval></RetrieveServiceContentResponse>)))
    soap("Login", body: envelope("<LoginResponse/>"), headers: { "Set-Cookie" => 'vmware_soap_session="52a1"; Path=/' })
    @logout = soap("Logout")
    soap("FindByInventoryPath", body: envelope(%(<FindByInventoryPathResponse xmlns="urn:vim25"><returnval type="VirtualMachine">42</returnval></FindByInventoryPathResponse>)))
  end

  it "reads the guest tools' state and the VM's guestinfo under the prefix, signed in and out" do
    props = soap("RetrievePropertiesEx", body: envelope(<<~XML))
      <RetrievePropertiesExResponse xmlns="urn:vim25"><returnval><objects><obj type="VirtualMachine">42</obj>
        <propSet><name>config.extraConfig</name><val><OptionValue><key>guestinfo.opworks.test</key><value>{"disk":"ok"}</value></OptionValue>
          <OptionValue><key>guestinfo.userdata</key><value>secret</value></OptionValue></val></propSet>
        <propSet><name>guest.toolsRunningStatus</name><val>guestToolsRunning</val></propSet></objects></returnval></RetrievePropertiesExResponse>
    XML
    expect(reader.read("test-debian13-2026-w48", prefix: "opworks.test")).to eq(described_class::Reading.new(tools_running: true, values: { "guestinfo.opworks.test" => '{"disk":"ok"}' }))
    expect(a_request(:post, sdk).with(body: %r{<vim25:inventoryPath>ha-datacenter/vm/test-debian13-2026-w48</vim25:inventoryPath>})).to have_been_made
    expect(a_request(:post, sdk).with(body: %r{<vim25:password>pw-&lt;&amp;&gt;</vim25:password>})).to have_been_made
    expect(props.with(headers: { "Cookie" => 'vmware_soap_session="52a1"' })).to have_been_requested
    expect(@logout).to have_been_requested
  end

  it "answers nil for a VM that isn't there yet, and raises on a refusal or an error answer" do
    soap("FindByInventoryPath", body: envelope(%(<FindByInventoryPathResponse xmlns="urn:vim25"/>)))
    expect(reader.read("test-x", prefix: "opworks.test")).to be_nil
    expect(@logout).to have_been_requested
    soap("Login", status: 500, body: envelope("<soapenv:Fault><faultstring>Cannot complete login</faultstring></soapenv:Fault>"))
    expect { reader.read("test-x", prefix: "opworks.test") }.to raise_error(described_class::Refused, "the host refused the sign-in: HTTP 500: Cannot complete login")
    soap("Login", body: envelope("<LoginResponse/>"), headers: { "Set-Cookie" => 'vmware_soap_session="52a1"; Path=/' })
    soap("FindByInventoryPath", status: 500, body: "busy")
    expect { reader.read("test-x", prefix: "opworks.test") }.to raise_error(described_class::Error, "the host answered HTTP 500")
  end

  it "signs in afresh on every read, sending no cookie from the last one (R108-7)" do
    soap("RetrievePropertiesEx", body: envelope(%(<RetrievePropertiesExResponse xmlns="urn:vim25"><returnval><objects><propSet><name>guest.toolsRunningStatus</name><val>guestToolsNotRunning</val></propSet></objects></returnval></RetrievePropertiesExResponse>)))
    expect(reader.read("test-x", prefix: "opworks.test")).to have_attributes(tools_running: false, values: {})
    soap("Login", body: envelope("<LoginResponse/>")) # no cookie this time
    reader.read("test-x", prefix: "opworks.test")
    expect(a_request(:post, sdk).with(body: /<vim25:RetrieveServiceContent>/) { |request| request.headers["Cookie"].nil? }).to have_been_made.twice
  end

  it "still raises the first error when signing out fails" do
    soap("FindByInventoryPath", status: 500, body: "busy")
    stub_request(:post, sdk).with(body: /<vim25:Logout>/).to_timeout
    expect { reader.read("test-x", prefix: "opworks.test") }.to raise_error(described_class::Error, "the host answered HTTP 500")
  end

  it "reads the guest's IPv4 address, nil without one, and restarts its guest (ACCESS-SEGMENTS, a VM moving into its tenant)" do
    address = ->(value) { soap("RetrievePropertiesEx", body: envelope(%(<RetrievePropertiesExResponse xmlns="urn:vim25"><returnval><objects><propSet><name>guest.ipAddress</name><val>#{value}</val></propSet></objects></returnval></RetrievePropertiesExResponse>))) }
    address.("10.27.192.2")
    expect(reader.ipv4("sandbox")).to eq("10.27.192.2")
    expect(a_request(:post, sdk).with(body: %r{<vim25:pathSet>guest.ipAddress</vim25:pathSet>})).to have_been_made
    address.("fe80::1")
    expect(reader.ipv4("sandbox")).to be_nil
    reboot = soap("RebootGuest", body: envelope("<RebootGuestResponse/>"))
    expect(reader.reboot("sandbox")).to be(true)
    expect(reboot.with(body: %r{<vim25:_this type="VirtualMachine">42</vim25:_this>})).to have_been_made
    soap("RebootGuest", status: 500, body: envelope("<soapenv:Fault><faultstring>Permission to perform this operation was denied.</faultstring></soapenv:Fault>"))
    expect { reader.reboot("sandbox") }.to raise_error(described_class::Fault, /Permission to perform this operation was denied/)
    soap("RebootGuest", status: 503, body: "busy") # no fault: whether the guest was asked isn't known
    expect { reader.reboot("sandbox") }.to raise_error { |error| expect(error).to be_instance_of(described_class::Error) }
    soap("FindByInventoryPath", body: envelope(%(<FindByInventoryPathResponse xmlns="urn:vim25"/>)))
    expect(reader.reboot("gone")).to be(false)
    expect(reader.ipv4("gone")).to be_nil
  end

  it "never reads a Docker bridge's address as the guest's: the first of its cards' that can be its own (VM-GUEST-ADDRESS)" do
    reported = ->(primary, *addresses) do
      cards = addresses.map { %(<ipAddress><ipAddress>#{_1}</ipAddress><prefixLength>24</prefixLength></ipAddress>) }.join
      soap("RetrievePropertiesEx", body: envelope(%(<RetrievePropertiesExResponse xmlns="urn:vim25"><returnval><objects><propSet><name>guest.ipAddress</name><val>#{primary}</val></propSet>) +
                                                  %(<propSet><name>guest.net</name><val><GuestNicInfo><ipConfig>#{cards}</ipConfig></GuestNicInfo></val></propSet></objects></returnval></RetrievePropertiesExResponse>)))
    end
    reported.("172.18.0.1", "172.18.0.1", "fe80::1", "169.254.0.9", "10.28.0.56")
    expect(reader.ipv4("shadetree")).to eq("10.28.0.56")
    expect(a_request(:post, sdk).with(body: %r{<vim25:pathSet>guest.ipAddress</vim25:pathSet><vim25:pathSet>guest.net</vim25:pathSet>})).to have_been_made
    reported.("10.27.192.3", "172.30.5.1", "10.27.192.3")
    expect(reader.ipv4("shadetree")).to eq("10.27.192.3")
    reported.("172.18.0.1", "172.18.0.1", "127.0.0.1")
    expect(reader.ipv4("shadetree")).to be_nil
  end

  it "reads whether the guest takes its address from DHCP, as its guest tools report it (review of ACCESS-SEGMENTS part 3)" do
    net = ->(*flags) do
      cards = flags.map { %(<GuestNicInfo><ipConfig><dhcp><ipv4><enable>#{_1}</enable></ipv4></dhcp></ipConfig></GuestNicInfo>) }.join
      soap("RetrievePropertiesEx", body: envelope(%(<RetrievePropertiesExResponse xmlns="urn:vim25"><returnval><objects><propSet><name>guest.net</name><val>#{cards}</val></propSet></objects></returnval></RetrievePropertiesExResponse>)))
    end
    net.("true")
    expect(reader.dhcp("sandbox")).to be(true)
    expect(a_request(:post, sdk).with(body: %r{<vim25:pathSet>guest.net</vim25:pathSet>})).to have_been_made
    net.("false", "true")
    expect(reader.dhcp("sandbox")).to be(true)
    net.("false")
    expect(reader.dhcp("sandbox")).to be(false)
    net.()
    expect(reader.dhcp("sandbox")).to be_nil # the guest tools don't say
    soap("FindByInventoryPath", body: envelope(%(<FindByInventoryPathResponse xmlns="urn:vim25"/>)))
    expect(reader.dhcp("gone")).to be_nil
  end

  # Volumes (VOLUME-DISKS part 3): an attached volume's Grow powers its instance off and on; sizes come from vSphere.
  describe "volumes" do
    def property(path, val, type: "VirtualMachine")
      stub_request(:post, sdk).with(body: %r{<vim25:type>#{type}</vim25:type><vim25:pathSet>#{Regexp.escape(path)}</vim25:pathSet>})
                              .to_return(status: 200, headers: { "Content-Type" => "text/xml" },
                                         body: envelope(%(<RetrievePropertiesExResponse xmlns="urn:vim25" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><returnval><objects><propSet><name>#{path}</name><val>#{val}</val></propSet></objects></returnval></RetrievePropertiesExResponse>)))
    end

    def task(*states, reason: nil)
      responses = states.map do |state|
        { status: 200, headers: { "Content-Type" => "text/xml" },
          body: envelope(%(<RetrievePropertiesExResponse xmlns="urn:vim25"><returnval><objects><propSet><name>info</name><val><key>haTask-1</key><state>#{state}</state>) +
                         (reason ? %(<error><localizedMessage>#{reason}</localizedMessage></error>) : "") + "#{yield if block_given?}</val></propSet></objects></returnval></RetrievePropertiesExResponse>") }
      end
      stub_request(:post, sdk).with(body: %r{<vim25:type>Task</vim25:type>}).to_return(*responses)
    end

    def no_vm = soap("FindByInventoryPath", body: envelope(%(<FindByInventoryPathResponse xmlns="urn:vim25"/>)))

    before { allow(reader).to receive(:sleep) }

    it "reads the power state and the guest tools, asks the guest to shut down, and powers the VM on, waiting for the task" do
      property("runtime.powerState", "poweredOn")
      expect(reader.power_state("db-1")).to eq("poweredOn")
      property("guest.toolsRunningStatus", "guestToolsNotRunning")
      expect(reader.tools_running?("db-1")).to be(false)
      property("guest.toolsRunningStatus", "guestToolsRunning")
      expect(reader.tools_running?("db-1")).to be(true)
      property("config.uuid", "4213a2b0-0000-0000-0000-000000000001")
      expect(reader.vm_id("db-1")).to eq("4213a2b0-0000-0000-0000-000000000001")
      shutdown = soap("ShutdownGuest", body: envelope("<ShutdownGuestResponse/>"))
      expect(reader.shutdown_guest("db-1")).to be(true)
      expect(shutdown.with(body: %r{<vim25:_this type="VirtualMachine">42</vim25:_this>})).to have_been_made
      soap("PowerOnVM_Task", body: envelope(%(<PowerOnVM_TaskResponse xmlns="urn:vim25"><returnval type="Task">haTask-1</returnval></PowerOnVM_TaskResponse>)))
      task("running", "success")
      expect(reader.power_on("db-1")).to be(true)
      expect(a_request(:post, sdk).with(body: %r{<vim25:obj type="Task">haTask-1</vim25:obj>})).to have_been_made.twice
      no_vm
      expect(reader.power_state("gone")).to be_nil
      expect(reader.tools_running?("gone")).to be(false)
      expect(reader.vm_id("gone")).to be_nil
      expect(reader.shutdown_guest("gone")).to be(false)
      expect(reader.power_on("gone")).to be(false)
    end

    it "raises when the task fails or doesn't finish, beating the run while it waits" do
      beats = 0
      reader = described_class.new(settings: { "server" => "esxi.lan", "user" => "svc-console" }, password: "pw", beat: -> { beats += 1 })
      allow(reader).to receive(:sleep)
      soap("PowerOnVM_Task", body: envelope(%(<PowerOnVM_TaskResponse xmlns="urn:vim25"><returnval type="Task">haTask-1</returnval></PowerOnVM_TaskResponse>)))
      task("error", reason: "The attempted operation cannot be performed in the current state (Powered on).")
      expect { reader.power_on("db-1") }.to raise_error(described_class::Error, "the host's task failed: The attempted operation cannot be performed in the current state (Powered on).")
      task("error")
      expect { reader.power_on("db-1") }.to raise_error(described_class::Error, "the host's task failed: no reason given")
      stub_const("VsphereGuestinfo::TASK_WAIT", -1.second)
      task("running")
      expect { reader.power_on("db-1") }.to raise_error(described_class::Error, /didn't finish within/)
      expect(beats).to be_positive
    end

    it "reads an attached disk's size from its VM, by its file, whole GB or not" do
      disks = ->(kb) do
        property("config.hardware.device", %(<VirtualDevice xsi:type="VirtualDisk"><key>2000</key><backing><fileName>[datastore1] db-1/db-1.vmdk</fileName></backing><capacityInKB>62914560</capacityInKB></VirtualDevice>) +
                                           %(<VirtualDevice xsi:type="VirtualDisk"><key>2001</key><backing><fileName>[datastore1] volumes/db-1/data.vmdk</fileName></backing><capacityInKB>#{kb}</capacityInKB></VirtualDevice>) +
                                           %(<VirtualDevice xsi:type="VirtualCdrom"><key>3000</key></VirtualDevice>))
      end
      disks.(209_715_200)
      expect(reader.attached_disk_gb("db-1", "volumes/db-1/data.vmdk")).to eq(200)
      disks.(1_572_864)
      expect(reader.attached_disk_gb("db-1", "volumes/db-1/data.vmdk")).to eq(1.5)
      expect(reader.attached_disk_gb("db-1", "volumes/db-1/logs.vmdk")).to be_nil
      disks.("")
      expect(reader.attached_disk_gb("db-1", "volumes/db-1/data.vmdk")).to be_nil
      no_vm
      expect(reader.attached_disk_gb("gone", "volumes/gone/data.vmdk")).to be_nil
    end

    it "reads a disk file's size with the datastore's browser, attached or not" do
      soap("FindByInventoryPath", body: envelope(%(<FindByInventoryPathResponse xmlns="urn:vim25"><returnval type="Datastore">ds-1</returnval></FindByInventoryPathResponse>)))
      property("browser", "ha-browser", type: "Datastore")
      soap("SearchDatastore_Task", body: envelope(%(<SearchDatastore_TaskResponse xmlns="urn:vim25"><returnval type="Task">haTask-1</returnval></SearchDatastore_TaskResponse>)))
      task("success") { %(<result><folderPath>[datastore1] volumes/web-old</folderPath><file><path>data.vmdk</path><capacityKb>52428800</capacityKb></file></result>) }
      expect(reader.file_disk_gb("volumes/web-old/data.vmdk")).to eq(50)
      expect(a_request(:post, sdk).with(body: %r{<vim25:inventoryPath>ha-datacenter/datastore/datastore1</vim25:inventoryPath>})).to have_been_made
      expect(a_request(:post, sdk).with(body: %r{<vim25:_this type="HostDatastoreBrowser">ha-browser</vim25:_this><vim25:datastorePath>\[datastore1\] volumes/web-old</vim25:datastorePath>.*VmDiskFileQuery.*<vim25:matchPattern>data.vmdk</vim25:matchPattern>}m)).to have_been_made
      expect(reader.file_disk_gb("volumes/web-old/logs.vmdk")).to be_nil
      logins = a_request(:post, sdk).with(body: /<vim25:Login>/)
      expect(logins).to have_been_made.times(2)
      task("error", reason: "NoPermission")
      found = reader.file_disk_gbs(%w[volumes/web-old/data.vmdk volumes/web-old/logs.vmdk])
      expect(found.transform_values { _1.is_a?(described_class::Error) ? _1.message : _1 }).to eq("volumes/web-old/data.vmdk" => "the host's task failed: NoPermission",
                                                                                                "volumes/web-old/logs.vmdk" => "the host's task failed: NoPermission")
      expect(logins).to have_been_made.times(3) # both, signed in once
      expect { reader.file_disk_gb("volumes/web-old/data.vmdk") }.to raise_error(described_class::Error, "the host's task failed: NoPermission")
      no_vm
      expect { reader.file_disk_gb("volumes/web-old/data.vmdk") }.to raise_error(described_class::Error, "the host has no datastore datastore1")
    end

    it "makes a folder with those above it, and takes one that is there for made" do
      soap("RetrieveServiceContent", body: envelope(%(<RetrieveServiceContentResponse xmlns="urn:vim25"><returnval><propertyCollector>pc</propertyCollector><searchIndex>si</searchIndex><sessionManager>sm</sessionManager><fileManager>ha-nfc-file-manager</fileManager></returnval></RetrieveServiceContentResponse>)))
      soap("FindByInventoryPath", body: envelope(%(<FindByInventoryPathResponse xmlns="urn:vim25"><returnval type="Datacenter">ha-dc</returnval></FindByInventoryPathResponse>)))
      soap("MakeDirectory", body: envelope(%(<MakeDirectoryResponse xmlns="urn:vim25"/>)))
      expect(reader.make_folder("volumes/web-1")).to be(true)
      asked = %(<vim25:MakeDirectory><vim25:_this type="FileManager">ha-nfc-file-manager</vim25:_this><vim25:name>[datastore1] volumes/web-1</vim25:name>) +
              %(<vim25:datacenter type="Datacenter">ha-dc</vim25:datacenter><vim25:createParentDirectories>true</vim25:createParentDirectories></vim25:MakeDirectory>)
      expect(a_request(:post, sdk).with(body: /#{Regexp.escape(asked)}/)).to have_been_made
      failed = ->(text, type = nil) { soap("MakeDirectory", status: 500, body: envelope(%(<soapenv:Fault><faultcode>ServerFaultCode</faultcode><faultstring>#{text}</faultstring><detail>#{%(<XFault xmlns="urn:vim25" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:type="#{type}"/>) if type}</detail></soapenv:Fault>))) }
      # What the owner's host said on 2026-12-23, which the provider doesn't take for it.
      failed.("Cannot complete the operation because the file or folder [datastore1] volumes/web-1 already exists")
      expect(reader.make_folder("volumes/web-1")).to be(false)
      failed.("In another language", "FileAlreadyExists")
      expect(reader.make_folder("volumes/web-1")).to be(false)
      failed.("Permission to perform this operation was denied.", "NoPermission")
      expect { reader.make_folder("volumes/web-1") }.to raise_error(described_class::Fault, "the host answered HTTP 500: Permission to perform this operation was denied.")
      no_vm
      expect { reader.make_folder("volumes/web-1") }.to raise_error(described_class::Error, "the host has no datacenter ha-datacenter")
    end

    it "says whether the datastore has a folder" do
      soap("FindByInventoryPath", body: envelope(%(<FindByInventoryPathResponse xmlns="urn:vim25"><returnval type="Datastore">ds-1</returnval></FindByInventoryPathResponse>)))
      property("browser", "ha-browser", type: "Datastore")
      soap("SearchDatastore_Task", body: envelope(%(<SearchDatastore_TaskResponse xmlns="urn:vim25"><returnval type="Task">haTask-1</returnval></SearchDatastore_TaskResponse>)))
      task("success")
      expect(reader.folder?("volumes/web-1")).to be(true)
      expect(a_request(:post, sdk).with(body: %r{<vim25:datastorePath>\[datastore1\] volumes/web-1</vim25:datastorePath>})).to have_been_made
      failing = ->(type) { task("error") { %(<error xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><fault xsi:type="#{type}"/><localizedMessage>said</localizedMessage></error>) } }
      failing.("FileNotFound")
      expect(reader.folder?("volumes/web-1")).to be(false)
      failing.("NoPermission")
      expect { reader.folder?("volumes/web-1") }.to raise_error(described_class::Error, "the host's task failed: said")
    end

    it "says a disk is there while its file or its data is, and that it isn't only when the host says what it found there" do
      property("browser", "ha-browser", type: "Datastore")
      soap("SearchDatastore_Task", body: envelope(%(<SearchDatastore_TaskResponse xmlns="urn:vim25"><returnval type="Task">haTask-1</returnval></SearchDatastore_TaskResponse>)))
      found = ->(*names, folder: "[datastore1] volumes/web-1/") { task("success") { %(<result><folderPath>#{folder}</folderPath>#{names.map { |name| "<file><path>#{name}</path></file>" }.join}</result>) } }
      there = -> { reader.file?("volumes/web-1/data.vmdk") }
      { [ "data.vmdk", "data-flat.vmdk" ] => true, [ "data.vmdk" ] => true, [ "data-flat.vmdk" ] => true, [ "data2.vmdk" ] => false, [] => false }.each do |names, is|
        found.(*names)
        expect(there.()).to be(is), names.inspect
      end
      expect(a_request(:post, sdk).with { |request| request.body.include?("<vim25:matchPattern>data.vmdk</vim25:matchPattern><vim25:matchPattern>data-flat.vmdk</vim25:matchPattern>") && request.body.exclude?("VmDiskFileQuery") }).to have_been_made.at_least_once
      found.(folder: "[datastore1] volumes/web-1")
      expect(there.()).to be(false)
      unsaid = [ described_class::Error, "the host didn't say what it found in volumes/web-1" ]
      found.(folder: "[datastore1] volumes/web-2/")
      expect(&there).to raise_error(*unsaid)
      task("success")
      expect(&there).to raise_error(*unsaid)
      failing = ->(type) { task("error") { %(<error xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><fault xsi:type="#{type}"/><localizedMessage>said</localizedMessage></error>) } }
      failing.("FileNotFound")
      expect(there.()).to be(false)
      failing.("NoPermission")
      expect(&there).to raise_error(described_class::Error, "the host's task failed: said")
    end

    it "names the datastore modules/placement puts volumes on" do
      placement = Rails.root.join("../tf-config/modules/placement").glob("*.tf").map(&:read).join
      expect(placement).to match(/"#{described_class::DATASTORE}"/)
    end
  end
end
