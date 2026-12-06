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
end
