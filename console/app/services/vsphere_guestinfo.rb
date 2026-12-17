# Reads what a VM reports through VMware guestinfo, over the ESXi host's vSphere SOAP API (/sdk), for the image test
# boot (P3-GATES, ADR 0014): whether its guest tools run (it booted) and the gates it wrote with vmware-rpctool. And,
# for a VM moving onto a tenant's network (ACCESS-SEGMENTS, ADR 0021 section 4), the address its guest tools report
# and a restart of its guest, so it asks the tenant's DHCP for a new one. Worker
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
    session(vm_name) do |content, vm|
      properties = properties(content, vm, "guest.toolsRunningStatus", "config.extraConfig")
      tools = properties.at_xpath("//vim25:propSet[vim25:name='guest.toolsRunningStatus']/vim25:val", NS)&.text
      values = properties.xpath("//vim25:propSet[vim25:name='config.extraConfig']//vim25:OptionValue", NS).to_h { [ _1.at_xpath("vim25:key", NS)&.text.to_s, _1.at_xpath("vim25:value", NS)&.text.to_s ] }
      Reading.new(tools_running: tools == "guestToolsRunning", values: values.select { |key, _| key.start_with?("guestinfo.#{prefix}") })
    end
  end

  # The IPv4 address the VM's guest tools report now, or nil (no VM by that name, tools not running, no address yet).
  # Never a Docker bridge's, link-local or loopback (VM-GUEST-ADDRESS): guest.ipAddress is whichever the tools list
  # first, which can be a bridge's, so then the first of the cards' (guest.net) that can be the VM's own.
  def ipv4(vm_name)
    session(vm_name) do |content, vm|
      found = properties(content, vm, "guest.ipAddress", "guest.net")
      primary = found.at_xpath("//vim25:propSet[vim25:name='guest.ipAddress']/vim25:val", NS)&.text
      cards = found.xpath("//vim25:propSet[vim25:name='guest.net']//vim25:ipConfig/vim25:ipAddress/vim25:ipAddress", NS).map(&:text)
      GuestAddress.pick(primary, cards)
    end
  end

  # Whether the guest takes its IPv4 address from DHCP, as its guest tools report it (guest.net's ipConfig): true when
  # any card does, false when every card that says is static, nil when none says or no VM has that name. open-vm-tools
  # on Linux often leaves it out.
  def dhcp(vm_name)
    session(vm_name) do |content, vm|
      flags = properties(content, vm, "guest.net").xpath("//vim25:ipConfig/vim25:dhcp/vim25:ipv4/vim25:enable", NS).map { _1.text == "true" }
      flags.empty? ? nil : flags.any?
    end
  end

  # Asks the VM's guest tools to restart the guest (RebootGuest, which needs VirtualMachine.Interact.Reset). Returns
  # false when no VM has that name; raises Error when the host refuses.
  def reboot(vm_name)
    session(vm_name) do |_content, vm|
      soap("<vim25:RebootGuest><vim25:_this type=\"VirtualMachine\">#{x(vm)}</vim25:_this></vim25:RebootGuest>")
      true
    end || false
  end

  private

  # Signs in afresh (review R108-7), finds the VM, yields the service content and the VM, and signs out. nil when no VM
  # has that name.
  def session(vm_name)
    @cookie = nil
    content = soap("<vim25:RetrieveServiceContent><vim25:_this type=\"ServiceInstance\">ServiceInstance</vim25:_this></vim25:RetrieveServiceContent>")
    session_manager = text(content, "sessionManager")
    login(session_manager)
    vm = find(text(content, "searchIndex"), vm_name) or return nil
    yield content, vm
  ensure
    logout(session_manager) if @cookie
  end

  def properties(content, vm, *paths)
    soap("<vim25:RetrievePropertiesEx><vim25:_this type=\"PropertyCollector\">#{x(text(content, 'propertyCollector'))}</vim25:_this>" \
         "<vim25:specSet><vim25:propSet><vim25:type>VirtualMachine</vim25:type>#{paths.map { "<vim25:pathSet>#{x(_1)}</vim25:pathSet>" }.join}</vim25:propSet>" \
         "<vim25:objectSet><vim25:obj type=\"VirtualMachine\">#{x(vm)}</vim25:obj></vim25:objectSet></vim25:specSet><vim25:options/></vim25:RetrievePropertiesEx>")
  end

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
