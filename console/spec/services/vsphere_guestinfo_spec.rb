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
    expect { reader.reboot("sandbox") }.to raise_error(described_class::Error, /Permission to perform this operation was denied/)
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
end
