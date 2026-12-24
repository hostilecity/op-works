require "rails_helper"

# The host's VMs' disks, and the one request that takes a volume's off its VM (VOLUME-DELETE-ATTACHED), against a stand-in
# for the host's API that answers from the VMs an example gives it.
RSpec.describe VsphereDisks do
  let(:sdk) { "https://esxi.lan/sdk" }
  let(:client) { described_class.new(settings: { "server" => "esxi.lan", "user" => "svc-console", "certificate_sha256" => nil }, password: "pw") }
  let(:path) { "volumes/db-1/logs.vmdk" }
  let(:file) { "[datastore1] volumes/db-1/logs.vmdk" }
  let(:root) { disk(2000, 0, "[datastore1] db-1/db-1.vmdk") }
  let(:data) { disk(2001, 1, "[datastore1] volumes/db-1/data.vmdk") }
  let(:logs) { disk(2002, 2, file) }
  let(:vms) { { "42" => { name: "db-1", disks: [ root, data, logs ] } } }
  let(:sent) { [] }
  # What the host does with the request: its answer, after changing the VMs as it would.
  let(:host) { { reconfigure: -> { vms["42"][:disks] -= [ logs ] } } }

  # chain: its own file, then its parents'.
  def disk(key, unit, *chain) = { key:, unit:, chain: }

  def envelope(body) = %(<?xml version="1.0"?><soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><soapenv:Body>#{body}</soapenv:Body></soapenv:Envelope>)

  def fault(text, detail = "") = { status: 500, body: envelope("<soapenv:Fault><faultstring>#{text}</faultstring><detail>#{detail}</detail></soapenv:Fault>") }

  def ok(body) = { status: 200, body: envelope(body) }

  def found(object, *sets) = ok(%(<RetrievePropertiesExResponse xmlns="urn:vim25"><returnval><objects><obj>#{object}</obj>#{sets.map { |name, value| "<propSet><name>#{name}</name><val>#{value}</val></propSet>" }.join}</objects></returnval></RetrievePropertiesExResponse>))

  def backing(chain, tag = "backing") = chain.empty? ? "" : %(<#{tag} xsi:type="VirtualDiskFlatVer2BackingInfo"><fileName>#{chain.first}</fileName><diskMode>persistent</diskMode>#{backing(chain.drop(1), 'parent')}</#{tag}>)

  def devices(disks)
    return "" if disks.nil?

    %(<VirtualDevice xsi:type="ParaVirtualSCSIController"><key>1000</key><busNumber>0</busNumber></VirtualDevice>) +
      disks.map { _1.is_a?(String) ? _1 : %(<VirtualDevice xsi:type="VirtualDisk"><key>#{_1[:key]}</key>#{backing(_1[:chain])}<controllerKey>#{_1.fetch(:controller, 1000)}</controllerKey><unitNumber>#{_1[:unit]}</unitNumber><capacityInKB>10485760</capacityInKB></VirtualDevice>) }.join
  end

  # snapshots: { reference => its disks }, one under the other.
  def snapshot(vm)
    tree = vm[:snapshots].keys.reverse.reduce("") { |below, ref| %(<childSnapshotList><snapshot type="VirtualMachineSnapshot">#{ref}</snapshot>#{below}</childSnapshotList>) }
    [ "snapshot", %(<currentSnapshot type="VirtualMachineSnapshot">#{vm[:snapshots].keys.last}</currentSnapshot><rootSnapshotList>#{tree}</rootSnapshotList>) ]
  end

  def described(ref)
    vm = vms.fetch(ref)
    return vm[:broken].is_a?(Hash) ? vm[:broken] : fault("inaccessible") if vm[:broken]

    found(ref, [ "name", vm[:name] ], [ "config.uuid", vm.fetch(:id, "uuid-#{ref}") ], [ "config.changeVersion", vm.fetch(:version, "2026-12-23T10:22:00.1Z") ], [ "config.hardware.device", devices(vm[:disks]) ],
          [ "runtime.powerState", vm.fetch(:power, "poweredOn") ], *([ snapshot(vm) ] if vm[:snapshots])).then { |given| vm[:missing] ? given.merge(body: given[:body].sub("</objects>", "<missingSet><path>snapshot</path></missingSet></objects>")) : given }
  end

  def answer(body)
    case body
    when /<vim25:RetrieveServiceContent>/
      ok(%(<RetrieveServiceContentResponse xmlns="urn:vim25"><returnval><sessionManager>ha-sessionmgr</sessionManager><searchIndex>ha-searchindex</searchIndex><propertyCollector>ha-pc</propertyCollector></returnval></RetrieveServiceContentResponse>))
    when /<vim25:Login>/ then ok("<LoginResponse/>").merge(headers: { "Set-Cookie" => 'vmware_soap_session="52a1"; Path=/' })
    when /<vim25:Logout>/ then ok("")
    when %r{<vim25:inventoryPath>ha-datacenter/vm(?:/([^<]+))?<}
      ref = $1 ? vms.find { |_, vm| vm[:name] == $1 }&.first : "ha-folder-vm"
      ok(%(<FindByInventoryPathResponse xmlns="urn:vim25">#{"<returnval>#{ref}</returnval>" if ref}</FindByInventoryPathResponse>))
    when /<vim25:pathSet>childEntity</ then found("ha-folder-vm", [ "childEntity", vms.keys.map { %(<ManagedObjectReference type="VirtualMachine">#{_1}</ManagedObjectReference>) }.join ])
    when %r{<vim25:obj type="VirtualMachineSnapshot">([^<]+)<} then found($1, [ "config.hardware.device", devices(vms.values.filter_map { |vm| vm[:snapshots]&.fetch($1, nil) }.first) ])
    when %r{<vim25:obj type="VirtualMachine">([^<]+)<} then described($1)
    when /<vim25:ReconfigVM_Task>/
      sent << body[%r{<soapenv:Body>(.*)</soapenv:Body>}m, 1]
      done = host.fetch(:reconfigure).call
      done.is_a?(Hash) ? done : ok(%(<ReconfigVM_TaskResponse xmlns="urn:vim25"><returnval>task-1</returnval></ReconfigVM_TaskResponse>))
    when /<vim25:obj type="Task">/ then host.fetch(:task, "<state>success</state>").then { _1.is_a?(Hash) ? _1 : found("task-1", [ "info", _1 ]) }
    else raise "the stand-in has no answer to #{body}"
    end
  end

  before { stub_request(:post, sdk).to_return { answer(_1.body).then { |given| { headers: { "Content-Type" => "text/xml" } }.merge(given) } } }

  def take_off(**with) = client.take_off("db-1", path, **{ id: "uuid-42", unit: 2 }.merge(with))

  it "takes the one disk with the volume's file off, keeping the file, and gives the VM as it is then" do
    after = take_off
    expect(after.disks.map(&:file)).to eq([ "[datastore1] db-1/db-1.vmdk", "[datastore1] volumes/db-1/data.vmdk" ])
    # The hand test's request, which the owner's host took (2026-12-23), word for word.
    values = { "VM" => "42", "VERSION" => "2026-12-23T10:22:00.1Z", "KEY" => "2002", "FILE" => file, "MODE" => "persistent", "CONTROLLER" => "1000", "UNIT" => "2", "KB" => "10485760" }
    expect(sent).to eq([ values.reduce(Rails.root.join("../tf-config/test-rename/detach.xml").read.strip) { |xml, (name, value)| xml.gsub("@#{name}@", value) } ])
    expect(sent.sole).not_to match(/fileOperation|destroy/i)
  end

  it "sends nothing when what is there isn't what was approved" do
    second = disk(2003, 3, file)
    { -> { vms["42"][:id] = "another" } => "db-1 isn't the VM it was: it was made again since",
      -> { vms["42"][:snapshots] = { "snap-1" => [ root, data ] } } => "db-1 has a snapshot: remove it in ESXi first",
      -> { vms["42"][:disks] = [ root, data, logs, second ] } => "db-1 has 2 disks with #{file}, not one",
      -> { vms["42"][:disks] = [ root, data ] } => "db-1 has 0 disks with #{file}, not one",
      -> { vms["42"][:disks] = [ root, data, disk(2002, 2, "[datastore1] volumes/db-1/logs-000001.vmdk", file) ] } => "#{file} is under another file on db-1, as after a snapshot: remove it in ESXi first",
      -> { vms["42"][:disks] = [ disk(2000, 0, file), data ] } => "#{file} is db-1's system disk",
      -> { vms["42"][:disks] = [ root, data, disk(2002, 4, file) ] } => "#{file} is at SCSI unit 4 on db-1, not 2",
      -> { vms["42"][:name] = "db-2" } => "the host has no VM called db-1" }.each do |change, words|
      vms["42"] = { name: "db-1", disks: [ root, data, logs ] }
      change.call
      expect { take_off }.to raise_error(described_class::NotTaken, words)
    end
    expect(sent).to be_empty
  end

  it "sends nothing for a VM read as off that is on by then" do
    take = -> { client.take_off("db-1", path, id: "uuid-42", unit: 2, off: true) }
    expect { take.() }.to raise_error(described_class::NotTaken, "db-1 was off and isn't any more")
    expect(sent.grep(/ReconfigVM_Task/)).to be_empty
    vms["42"][:power] = "poweredOff"
    expect(take.().disks.size).to eq(2)
  end

  it "says a denied permission apart from another refusal, asked or while it runs, and either from no answer" do
    { fault("Permission to perform this operation was denied.", %(<NoPermissionFault xsi:type="NoPermission"><privilegeId>VirtualMachine.Config.RemoveDisk</privilegeId></NoPermissionFault>)) => described_class::Denied,
      fault("Another task is already in progress.", %(<x xsi:type="TaskInProgress"/>)) => described_class::Fault, { status: 503, body: "busy" } => described_class::Error }.each do |given, error|
      host[:reconfigure] = -> { given }
      expect { take_off }.to raise_error { expect(_1).to be_instance_of(error) }
    end
    host[:reconfigure] = -> { }
    host[:task] = %(<state>error</state><error><fault xsi:type="NoPermission"/><localizedMessage>Permission to perform this operation was denied.</localizedMessage></error>)
    expect { take_off }.to raise_error(described_class::Denied, "the host's task failed: Permission to perform this operation was denied.")
    host[:task] = %(<state>error</state><error><fault xsi:type="InvalidState"/><localizedMessage>said</localizedMessage></error>)
    expect { take_off }.to raise_error { expect(_1).to be_instance_of(described_class::Error) }
  end

  # The disk is off by then: none of these may say that nothing was done.
  it "never says that nothing was done for a refusal after the request was sent" do
    denied = fault("Permission to perform this operation was denied.", %(<x xsi:type="NoPermission"/>))
    gone = fault("The object has already been deleted.", %(<x xsi:type="ManagedObjectNotFound"/>))
    ended = fault("The session is not authenticated.", %(<x xsi:type="NotAuthenticated"/>))
    off = host[:reconfigure]
    [ denied, gone, ended ].each do |given|
      vms["42"] = { name: "db-1", disks: [ root, data, logs ] }
      host[:task] = given # reading the task
      expect { take_off }.to raise_error { expect(_1).to be_instance_of(described_class::Error) }
      host.delete(:task)
      vms["42"] = { name: "db-1", disks: [ root, data, logs ] }
      host[:reconfigure] = -> { off.call && vms["42"].store(:broken, given) && nil } # reading the VM again
      expect { take_off }.to raise_error { expect(_1).to be_instance_of(described_class::Error) }
      host[:reconfigure] = off
    end
    vms["42"] = { name: "db-1", disks: [ root, data, logs ] }
    host[:reconfigure] = -> { off.call && ok(%(<ReconfigVM_TaskResponse xmlns="urn:vim25"/>)) }
    expect { take_off }.to raise_error { expect([ _1.class, _1.message ]).to eq([ described_class::Error, "the host named no task for the request" ]) }
    expect(sent.size).to eq(7)
  end

  it "sends nothing while the host leaves out what the request goes by" do
    { { version: "" } => "the host didn't say which VM db-1 is, or its version", { id: "" } => "the host didn't say which VM db-1 is, or its version",
      { disks: [ root, data, logs.merge(key: "") ] } => "the host didn't say which device #{file} is on db-1",
      { disks: [ root, data, logs.merge(controller: "") ] } => "the host didn't say which device #{file} is on db-1" }.each do |changed, words|
      vms["42"] = { name: "db-1", disks: [ root, data, logs ] }.merge(changed)
      expect { take_off(id: changed.fetch(:id, "uuid-42")) }.to raise_error(described_class::NotTaken, words)
    end
    expect(sent).to be_empty
  end

  it "trusts no answer without the system disk, before the request or after it" do
    vms["42"][:disks] = [ data, logs ]
    expect { take_off }.to raise_error(described_class::Error, "the host didn't list db-1's system disk, so its answer can't be trusted")
    expect(sent).to be_empty
    vms["42"][:disks] = [ root, data, logs ]
    host[:reconfigure] = -> { vms["42"][:disks] = [ data ] }
    expect { take_off }.to raise_error { expect([ _1.class, _1.message ]).to eq([ described_class::Error, "the host didn't list db-1's system disk, so its answer can't be trusted" ]) }
    expect(sent.size).to eq(1)
  end

  it "takes no success for true: the disk is off, and every other one as it was" do
    host[:reconfigure] = -> { }
    expect { take_off }.to raise_error(described_class::Error, "db-1 still has #{file} after the host took it off")
    host[:reconfigure] = -> { vms["42"][:disks] = [ root ] }
    expect { take_off }.to raise_error(described_class::Error, "db-1's other disks aren't as they were after #{file} was taken off")
  end

  it "reads one VM as it is now, nil when there is none, and doesn't trust an answer without its system disk" do
    vms["42"][:power] = "poweredOff"
    expect(client.machine("db-1")).to have_attributes(name: "db-1", id: "uuid-42", power: "poweredOff", snapshots: false, disks: have_attributes(size: 3))
    expect(client.machine("db-9")).to be_nil
    vms["42"][:disks] = []
    expect { client.machine("db-1") }.to raise_error(described_class::Error, "the host didn't list db-1's system disk, so its answer can't be trusted")
  end

  describe "which VMs have a volume's file" do
    let(:other) { disk(2000, 0, "[datastore1] web-9/web-9.vmdk") }

    def having = client.having(path).then { [ _1.names, _1.unread, _1.none? ] }

    it "is every one, whatever its name, that has it as a disk or under one, now or in a snapshot" do
      vms["43"] = { name: "web-9", disks: [ other ] }
      expect(having).to eq([ [ "db-1" ], [], false ])
      vms["42"][:disks] = [ root, data ]
      expect(having).to eq([ [], [], true ])
      vms["43"][:disks] = [ other, disk(2001, 1, "[datastore1] web-9/logs-000002.vmdk", "[datastore1] web-9/logs-000001.vmdk", file) ]
      expect(having).to eq([ [ "web-9" ], [], false ])
      vms["43"] = { name: "web-9", disks: [ other ], snapshots: { "snap-1" => [ other ], "snap-2" => [ other, logs ], "snap-3" => [ other ] } } # only in one that isn't the current
      expect(having).to eq([ [ "web-9" ], [], false ])
      vms["43"] = { name: "web-9", disks: [ other, disk(2001, 1, "[datastore1] volumes/db-1/logs2.vmdk") ] } # a name that only starts alike
      expect(having).to eq([ [], [], true ])
    end

    it "isn't none for a VM whose devices, snapshots or snapshots' devices the host leaves out" do
      vms["42"][:disks] = [ root, data ]
      [ { disks: nil }, { missing: true }, { snapshots: {} }, { snapshots: { "snap-1" => nil } } ].each do |left_out|
        vms["43"] = { name: "web-9", disks: [ other ] }.merge(left_out)
        expect(having).to eq([ [], [ "web-9" ], false ]), left_out.inspect
      end
    end

    it "isn't none for a VM with a disk the host half describes: no size, no backing, or no name of its file or of one under it" do
      vms["42"][:disks] = [ root, data ]
      half = ->(inner) { %(<VirtualDevice xsi:type="VirtualDisk"><key>2002</key>#{inner}<controllerKey>1000</controllerKey><unitNumber>2</unitNumber></VirtualDevice>) }
      size = "<capacityInKB>10485760</capacityInKB>"
      backed = ->(inner) { %(<backing xsi:type="VirtualDiskFlatVer2BackingInfo">#{inner}</backing>) }
      [ backed.("<fileName>[datastore1] web-9/a.vmdk</fileName>"), size, backed.("<diskMode>persistent</diskMode>") + size, backed.("<fileName></fileName>") + size,
        backed.("<fileName>[datastore1] web-9/a.vmdk</fileName><parent><diskMode>persistent</diskMode></parent>") + size ].each do |inner|
        vms["43"] = { name: "web-9", disks: [ other, half.(inner) ] }
        expect(having).to eq([ [], [ "web-9" ], false ]), inner
        vms["43"] = { name: "web-9", disks: [ other ], snapshots: { "snap-1" => [ other, half.(inner) ] } }
        expect(having).to eq([ [], [ "web-9" ], false ]), "in a snapshot: #{inner}"
      end
    end

    it "can't be told from a list with no VMs" do
      vms.clear
      expect { having }.to raise_error(described_class::Error, "the host listed no VMs, so its answer can't be trusted")
    end

    it "reads a VM with no disk, or none at unit 0, as any other" do
      vms["42"][:disks] = [ root, data ]
      vms["43"] = { name: "web-9", disks: [] }
      vms["44"] = { name: "web-8", disks: [ disk(2001, 1, "[datastore1] web-8/web-8.vmdk") ] }
      expect(having).to eq([ [], [], true ])
      vms["44"][:disks] << logs
      expect(having).to eq([ [ "web-8" ], [], false ])
    end

    it "isn't none while the host doesn't describe one, which may have it" do
      vms["42"][:disks] = [ root, data ]
      vms["43"] = { name: "web-9", broken: true }
      expect(having).to eq([ [], [ "VM 43" ], false ]) # nor its name
    end
  end
end
