# Reads what a VM reports through VMware guestinfo, over the ESXi host's vSphere SOAP API (/sdk), for the image test
# boot (P3-GATES, ADR 0014): whether its guest tools run (it booted) and the gates it wrote with vmware-rpctool. Worker
# only: it signs in with the vSphere integration's credential, over the pinned or CA-checked certificate, and signs out.
# Raises Integrations::Http::Unreachable or VsphereGuestinfo::Error.
class VsphereGuestinfo
  class Error < StandardError; end
  # The host refused the sign-in: polling again won't help.
  class Refused < Error; end

  NS = { "soapenv" => "http://schemas.xmlsoap.org/soap/envelope/", "vim25" => "urn:vim25" }.freeze
  # A standalone host's only datacenter (ADR 0005); the VM is at the top of its VM folder, as Terraform creates it.
  DATACENTER = "ha-datacenter".freeze

  Reading = Data.define(:tools_running, :values)

  # settings: the vSphere integration's (server, user, certificate_sha256). beat: called before each request.
  def initialize(settings:, password:, beat: -> { })
    @settings = settings
    @password = password
    @http = Integrations::Http.new(pin: settings["certificate_sha256"], beat:)
  end

  # The VM's guest tools state and its guestinfo.<prefix>* values, or nil when no VM has that name.
  def read(vm_name, prefix:)
    @cookie = nil # every read signs in afresh (review R108-7)
    content = soap("<vim25:RetrieveServiceContent><vim25:_this type=\"ServiceInstance\">ServiceInstance</vim25:_this></vim25:RetrieveServiceContent>")
    session_manager = text(content, "sessionManager")
    login(session_manager)
    vm = find(text(content, "searchIndex"), vm_name) or return nil
    properties = soap("<vim25:RetrievePropertiesEx><vim25:_this type=\"PropertyCollector\">#{x(text(content, 'propertyCollector'))}</vim25:_this>" \
                      "<vim25:specSet><vim25:propSet><vim25:type>VirtualMachine</vim25:type><vim25:pathSet>guest.toolsRunningStatus</vim25:pathSet>" \
                      "<vim25:pathSet>config.extraConfig</vim25:pathSet></vim25:propSet><vim25:objectSet><vim25:obj type=\"VirtualMachine\">#{x(vm)}</vim25:obj>" \
                      "</vim25:objectSet></vim25:specSet><vim25:options/></vim25:RetrievePropertiesEx>")
    tools = properties.at_xpath("//vim25:propSet[vim25:name='guest.toolsRunningStatus']/vim25:val", NS)&.text
    values = properties.xpath("//vim25:propSet[vim25:name='config.extraConfig']//vim25:OptionValue", NS).to_h { [ _1.at_xpath("vim25:key", NS)&.text.to_s, _1.at_xpath("vim25:value", NS)&.text.to_s ] }
    Reading.new(tools_running: tools == "guestToolsRunning", values: values.select { |key, _| key.start_with?("guestinfo.#{prefix}") })
  ensure
    logout(session_manager) if @cookie
  end

  private

  def find(search_index, vm_name)
    found = soap("<vim25:FindByInventoryPath><vim25:_this type=\"SearchIndex\">#{x(search_index)}</vim25:_this>" \
                 "<vim25:inventoryPath>#{x("#{DATACENTER}/vm/#{vm_name}")}</vim25:inventoryPath></vim25:FindByInventoryPath>")
    found.at_xpath("//vim25:returnval", NS)&.text.presence
  end

  def login(session_manager)
    response = raw_soap("<vim25:Login><vim25:_this type=\"SessionManager\">#{x(session_manager)}</vim25:_this><vim25:userName>#{x(@settings['user'])}</vim25:userName>" \
                        "<vim25:password>#{x(@password)}</vim25:password></vim25:Login>")
    raise Refused, "the host refused the sign-in: #{fault(response)}" unless response.ok?

    @cookie = response.header("set-cookie").to_s[/vmware_soap_session="?[^";]+"?/]
  end

  def logout(session_manager)
    raw_soap("<vim25:Logout><vim25:_this type=\"SessionManager\">#{x(session_manager)}</vim25:_this></vim25:Logout>")
  rescue Integrations::Http::Unreachable
    nil
  ensure
    @cookie = nil
  end

  def soap(body)
    response = raw_soap(body)
    raise Error, "the host answered #{fault(response)}" unless response.ok?

    Nokogiri::XML(response.body)
  end

  def raw_soap(body)
    envelope = %(<?xml version="1.0" encoding="UTF-8"?><soapenv:Envelope xmlns:soapenv="#{NS['soapenv']}" xmlns:vim25="urn:vim25"><soapenv:Body>#{body}</soapenv:Body></soapenv:Envelope>)
    headers = { "Content-Type" => "text/xml; charset=utf-8", "SOAPAction" => "urn:vim25/6.5", "Accept" => "text/xml" }
    headers["Cookie"] = @cookie if @cookie
    @http.post("https://#{@settings['server']}/sdk", body: envelope, headers:)
  end

  def text(doc, name) = doc.at_xpath("//vim25:#{name}", NS)&.text

  def fault(response)
    text = Nokogiri::XML(response.body).at_xpath("//faultstring")&.text
    [ "HTTP #{response.status}", text.presence&.first(200) ].compact.join(": ")
  end

  def x(value) = ERB::Util.html_escape(value.to_s)
end
