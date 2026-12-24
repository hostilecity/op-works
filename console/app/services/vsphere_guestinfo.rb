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
  # The host answered a request with a fault: it was not done. Any other Error, and no answer, leaves that open.
  class Fault < Error; end
  # The account lacks a privilege the request needs: it was not done.
  class Denied < Fault; end
  # The same, said by a task that failed for it, rather than by the answer to a request.
  class TaskDenied < Denied; end
  # A task that failed because the file or folder it names isn't there.
  class NotFound < Error; end

  NS = { "soapenv" => "http://schemas.xmlsoap.org/soap/envelope/", "vim25" => "urn:vim25" }.freeze
  # A standalone host's only datacenter (ADR 0005); the VM is at the top of its VM folder, as Terraform creates it.
  DATACENTER = "ha-datacenter".freeze
  # The datastore volumes are on, as modules/placement names it (a spec keeps them equal).
  DATASTORE = "datastore1".freeze
  TASK_WAIT = 10.minutes
  TASK_POLL = 2

  Reading = Data.define(:tools_running, :values)

  # settings: the vSphere integration's (server, user, certificate_sha256). beat: called before each request.
  def initialize(settings:, password:, beat: -> { })
    @settings = settings
    @password = password
    @beat = beat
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
  # false when no VM has that name; raises Fault or Refused when the host refuses. It returns as soon as the guest is asked:
  # it doesn't mean the guest restarted.
  def reboot(vm_name)
    session(vm_name) do |_content, vm|
      soap("<vim25:RebootGuest><vim25:_this type=\"VirtualMachine\">#{x(vm)}</vim25:_this></vim25:RebootGuest>")
      true
    end || false
  end

  # Volumes (VOLUME-DISKS, ADR 0017): what an attached volume's Grow and an unattached volume's size need. Each signs in
  # afresh, as above.

  # The VM's power state, as vSphere names it: poweredOn, poweredOff or suspended; nil when no VM has that name.
  def power_state(vm_name)
    session(vm_name) { |content, vm| properties(content, vm, "runtime.powerState").at_xpath("//vim25:propSet/vim25:val", NS)&.text }
  end

  # The VM's UUID (config.uuid), which the provider takes for its id; nil when no VM has that name. A rebuild tells the
  # VM it replaces from the new one by it (VOLUME-REBUILD).
  def vm_id(vm_name)
    session(vm_name) { |content, vm| properties(content, vm, "config.uuid").at_xpath("//vim25:propSet/vim25:val", NS)&.text.presence }
  end

  # Whether the VM's guest tools run, so its guest has booted; false when no VM has that name.
  def tools_running?(vm_name)
    session(vm_name) { |content, vm| properties(content, vm, "guest.toolsRunningStatus").at_xpath("//vim25:propSet/vim25:val", NS)&.text == "guestToolsRunning" } || false
  end

  # Asks the guest to shut down cleanly through its tools (ShutdownGuest, VirtualMachine.Interact.PowerOff). Returns false
  # when no VM has that name; raises Error when the host refuses, as when the tools aren't running.
  def shutdown_guest(vm_name)
    session(vm_name) do |_content, vm|
      soap("<vim25:ShutdownGuest><vim25:_this type=\"VirtualMachine\">#{x(vm)}</vim25:_this></vim25:ShutdownGuest>")
      true
    end || false
  end

  # Powers the VM on (PowerOnVM_Task) and waits for the task. Returns false when no VM has that name; raises Error when
  # the task fails.
  def power_on(vm_name)
    session(vm_name) do |content, vm|
      task = soap("<vim25:PowerOnVM_Task><vim25:_this type=\"VirtualMachine\">#{x(vm)}</vim25:_this></vim25:PowerOnVM_Task>").at_xpath("//vim25:returnval", NS)&.text
      wait_task(content, task)
      true
    end || false
  end

  # The size in GB of the VM's disk backed by path (volumes/<instance>/<name>.vmdk), as vSphere reports it now; nil when
  # no VM has that name or none of its disks is that file.
  def attached_disk_gb(vm_name, path)
    session(vm_name) do |content, vm|
      disk = properties(content, vm, "config.hardware.device").xpath("//vim25:VirtualDevice", NS).find do |device|
        DISK_PATH.call(device.at_xpath("vim25:backing/vim25:fileName", NS)&.text) == path
      end
      disk && gb(disk.at_xpath("vim25:capacityInKB", NS)&.text)
    end
  end

  # The size in GB of a disk file on the datastore, attached or not, read with the datastore's browser
  # (SearchDatastore_Task, Datastore.Browse); nil when there is no such file.
  def file_disk_gb(path)
    found = file_disk_gbs([ path ]).fetch(path)
    raise found if found.is_a?(Error)

    found
  end

  # Each disk file's size, as file_disk_gb, signed in once: path => GB, nil when there is no such file, or the Error
  # its search raised, so one that fails doesn't stop the others. Raises Error when the datastore itself can't be read.
  def file_disk_gbs(paths)
    connected do |content|
      browser = datastore_browser(content)
      paths.index_with do |path|
        search_disk(content, browser, path)
      rescue Error => e
        e
      end
    end
  end

  # Whether the datastore has anything of the disk: its file, or the one with its data (<name>-flat.vmdk), which a damaged or
  # missing first one leaves behind. By name, as a search for disks leaves out one that isn't whole. Not there only when the
  # host says what it found in that very folder, or that there is no such folder; any other answer raises Error.
  def file?(path)
    folder, file = File.split(path)
    names = [ file, "#{file.delete_suffix('.vmdk')}-flat.vmdk" ]
    connected do |content|
      result = wait_task(content, search_names(datastore_browser(content), folder, names)).at_xpath("//vim25:result", NS)
      raise Error, "the host didn't say what it found in #{folder}" unless result&.at_xpath("vim25:folderPath", NS)&.text.to_s.chomp("/") == "[#{DATASTORE}] #{folder}"

      result.xpath("vim25:file/vim25:path", NS).any? { names.include?(_1.text) }
    rescue NotFound
      false
    end
  end

  # Makes a folder on the datastore, with those above it (FileManager's MakeDirectory, Datastore.FileManagement, as
  # Terraform's own creation of a disk file needs). Returns true when it made it, false when it was there already.
  def make_folder(path)
    connected do |content|
      datacenter = find(text(content, "searchIndex"), DATACENTER) or raise Error, "the host has no datacenter #{DATACENTER}"
      response = raw_soap("<vim25:MakeDirectory><vim25:_this type=\"FileManager\">#{x(text(content, 'fileManager'))}</vim25:_this><vim25:name>#{x("[#{DATASTORE}] #{path}")}</vim25:name>" \
                          "<vim25:datacenter type=\"Datacenter\">#{x(datacenter)}</vim25:datacenter><vim25:createParentDirectories>true</vim25:createParentDirectories></vim25:MakeDirectory>")
      next true if response.ok?
      next false if faults(Nokogiri::XML(response.body)).include?("FileAlreadyExists") || fault_text(response).to_s.end_with?("already exists") # as the host says it (2026-12-23)

      raise (fault_text(response) ? Fault : Error), "the host answered #{fault(response)}"
    end
  end

  # Whether the datastore has the folder.
  def folder?(path)
    connected do |content|
      wait_task(content, search(datastore_browser(content), path, "*"))
      true
    rescue NotFound
      false
    end
  end

  # A disk's path as modules/vm and vsphere_virtual_disk give it, from vSphere's "[datastore] folder/file.vmdk".
  DISK_PATH = ->(name) { name.to_s.sub(/\A\[[^\]]*\]\s*/, "").delete_prefix("/") }

  private

  def datastore_browser(content)
    datastore = find(text(content, "searchIndex"), "#{DATACENTER}/datastore/#{DATASTORE}") or raise Error, "the host has no datastore #{DATASTORE}"
    object_properties(content, "Datastore", datastore, "browser").at_xpath("//vim25:propSet/vim25:val", NS)&.text
  end

  def search_disk(content, browser, path)
    folder, file = File.split(path)
    found = wait_task(content, search(browser, folder, file)).xpath("//vim25:file", NS).find { _1.at_xpath("vim25:path", NS)&.text == file }
    found && gb(found.at_xpath("vim25:capacityKb", NS)&.text)
  end

  # Starts a search of a folder for files of any kind with these names; returns the task.
  def search_names(browser, folder, names)
    soap("<vim25:SearchDatastore_Task><vim25:_this type=\"HostDatastoreBrowser\">#{x(browser)}</vim25:_this>" \
         "<vim25:datastorePath>#{x("[#{DATASTORE}] #{folder}")}</vim25:datastorePath><vim25:searchSpec>" \
         "<vim25:details><vim25:fileType>true</vim25:fileType><vim25:fileSize>false</vim25:fileSize><vim25:modification>false</vim25:modification><vim25:fileOwner>false</vim25:fileOwner></vim25:details>" \
         "#{names.map { "<vim25:matchPattern>#{x(_1)}</vim25:matchPattern>" }.join}</vim25:searchSpec></vim25:SearchDatastore_Task>").at_xpath("//vim25:returnval", NS)&.text
  end

  # Starts a search of a folder for disk files of that name; returns the task.
  def search(browser, folder, file)
    soap("<vim25:SearchDatastore_Task><vim25:_this type=\"HostDatastoreBrowser\">#{x(browser)}</vim25:_this>" \
                "<vim25:datastorePath>#{x("[#{DATASTORE}] #{folder}")}</vim25:datastorePath><vim25:searchSpec>" \
                "<vim25:query xsi:type=\"vim25:VmDiskFileQuery\"><vim25:details><vim25:diskType>false</vim25:diskType><vim25:capacityKb>true</vim25:capacityKb>" \
                "<vim25:hardwareVersion>false</vim25:hardwareVersion></vim25:details></vim25:query><vim25:details><vim25:fileType>true</vim25:fileType>" \
                "<vim25:fileSize>false</vim25:fileSize><vim25:modification>false</vim25:modification><vim25:fileOwner>false</vim25:fileOwner></vim25:details>" \
                "<vim25:matchPattern>#{x(file)}</vim25:matchPattern></vim25:searchSpec></vim25:SearchDatastore_Task>").at_xpath("//vim25:returnval", NS)&.text
  end

  # A whole number of GB, from KB, or the exact figure when it isn't whole; nil for none.
  def gb(kb)
    return nil if kb.blank?

    value = kb.to_i / 1_048_576.0
    value == value.floor ? value.to_i : value.round(2)
  end

  # Signs in afresh (review R108-7), finds the VM, yields the service content and the VM, and signs out. nil when no VM
  # has that name.
  def session(vm_name)
    connected do |content|
      vm = find(text(content, "searchIndex"), "#{DATACENTER}/vm/#{vm_name}") or next nil
      yield content, vm
    end
  end

  # Signs in afresh, yields the service content, and signs out.
  def connected
    @cookie = nil
    content = soap("<vim25:RetrieveServiceContent><vim25:_this type=\"ServiceInstance\">ServiceInstance</vim25:_this></vim25:RetrieveServiceContent>")
    session_manager = text(content, "sessionManager")
    login(session_manager)
    yield content
  ensure
    logout(session_manager) if @cookie
  end

  def properties(content, vm, *paths) = object_properties(content, "VirtualMachine", vm, *paths)

  def object_properties(content, type, object, *paths)
    soap("<vim25:RetrievePropertiesEx><vim25:_this type=\"PropertyCollector\">#{x(text(content, 'propertyCollector'))}</vim25:_this>" \
         "<vim25:specSet><vim25:propSet><vim25:type>#{x(type)}</vim25:type>#{paths.map { "<vim25:pathSet>#{x(_1)}</vim25:pathSet>" }.join}</vim25:propSet>" \
         "<vim25:objectSet><vim25:obj type=\"#{x(type)}\">#{x(object)}</vim25:obj></vim25:objectSet></vim25:specSet><vim25:options/></vim25:RetrievePropertiesEx>")
  end

  # Waits for a task, up to TASK_WAIT, beating the run between looks: its info as XML once it succeeded, or Error.
  def wait_task(content, task)
    deadline = Time.current + TASK_WAIT
    loop do
      info = object_properties(content, "Task", task, "info")
      case info.at_xpath("//vim25:state", NS)&.text
      when "success" then return info
      when "error" then raise task_error(info), "the host's task failed: #{info.at_xpath('//vim25:localizedMessage', NS)&.text.presence || 'no reason given'}"
      end
      raise Error, "the host's task didn't finish within #{TASK_WAIT.inspect}" if Time.current > deadline

      @beat.call
      sleep(TASK_POLL)
    end
  end

  def task_error(info)
    kinds = faults(info)
    return NotFound if kinds.include?("FileNotFound")

    kinds.include?("NoPermission") ? TaskDenied : Error
  end

  def find(search_index, inventory_path)
    found = soap("<vim25:FindByInventoryPath><vim25:_this type=\"SearchIndex\">#{x(search_index)}</vim25:_this>" \
                 "<vim25:inventoryPath>#{x(inventory_path)}</vim25:inventoryPath></vim25:FindByInventoryPath>")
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
    unless response.ok?
      kind = if faults(Nokogiri::XML(response.body)).include?("NoPermission") then Denied
      else fault_text(response) ? Fault : Error
      end
      raise kind, "the host answered #{fault(response)}"
    end

    Nokogiri::XML(response.body)
  end

  def raw_soap(body)
    envelope = %(<?xml version="1.0" encoding="UTF-8"?><soapenv:Envelope xmlns:soapenv="#{NS['soapenv']}" xmlns:vim25="urn:vim25" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><soapenv:Body>#{body}</soapenv:Body></soapenv:Envelope>)
    headers = { "Content-Type" => "text/xml; charset=utf-8", "SOAPAction" => "urn:vim25/6.5", "Accept" => "text/xml" }
    headers["Cookie"] = @cookie if @cookie
    @http.post("https://#{@settings['server']}/sdk", body: envelope, headers:)
  end

  def text(doc, name) = doc.at_xpath("//vim25:#{name}", NS)&.text

  # The kinds of fault a document names, by the type of each, without its prefix.
  def faults(doc) = doc.xpath("//@xsi:type", "xsi" => "http://www.w3.org/2001/XMLSchema-instance").map { _1.value.split(":").last }

  def fault_text(response) = Nokogiri::XML(response.body).at_xpath("//faultstring")&.text.presence

  def fault(response) = [ "HTTP #{response.status}", fault_text(response)&.first(200) ].compact.join(": ")

  def x(value) = ERB::Util.html_escape(value.to_s)
end
