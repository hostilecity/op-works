module Integrations
  module Checks
    # A standalone ESXi host through its vSphere SOAP API (/sdk): signs in, refuses root, and reads the account's own
    # privileges on the host's root folder. It must hold what Terraform needs to manage instances and nothing that changes the
    # host's configuration or its permissions (NFR-1). A standalone host has no folders or pools to fence.
    #
    # How the privileges are read depends on what the host supports: FetchUserPrivilegeOnEntities (vCenter; a standalone
    # ESXi 7 host answers "not supported", seen on the first real host), else HasPrivilegeOnEntity for this session,
    # asked about what Terraform needs and every forbidden privilege the host lists, else the account's own permissions
    # on the host and the privileges of their roles.
    class Vsphere < Check
      # VirtualMachine.Interact.Reset: the worker restarts a VM's guest after moving it into its tenant (ADR 0021
      # section 4; owner, 2026-12-12).
      NEEDED = %w[VirtualMachine.Inventory.Create VirtualMachine.Inventory.Delete VirtualMachine.Config.AddNewDisk
                  VirtualMachine.Interact.PowerOn Datastore.AllocateSpace Network.Assign Resource.AssignVMToPool VirtualMachine.Interact.Reset].freeze
      # What volumes need beyond Terraform (VOLUME-DISKS part 3, ADR 0017; owner, 2026-12-20), by the names the host
      # client shows: reading an unattached volume's size with the datastore's browser, and shutting a guest down for an
      # attached volume's Grow (owner, 2026-12-20; powering it on again is VirtualMachine.Interact.PowerOn, in NEEDED), and
      # making a new volume's folder (Runs::VolumeFolders), which Terraform's own creation of the disk file needs too.
      VOLUMES = { "Datastore.Browse" => "Datastore > Browse datastore", "Datastore.FileManagement" => "Datastore > Low level file operations",
                  "VirtualMachine.Interact.PowerOff" => "Virtual machine > Interaction > Power off" }.freeze
      # What taking a volume's disk off an instance needs (VOLUME-DELETE-ATTACHED), and no more than that: without it only
      # Detach is refused. The ways its answer is read (remove_disk), the surest first, in the words of the result. Only
      # reads: nothing is tried on an instance.
      REMOVE_DISK = "VirtualMachine.Config.RemoveDisk".freeze
      WAYS = { "instance" => "this session's own role on an instance", "account" => "the account's privileges on the host", "session" => "this session's privileges on the host",
               "roles" => "the roles granted to the account on the host" }.freeze
      FORBIDDEN = /\A(?:Host\.Config\.|Authorization\.|Global\.Settings\z|Global\.Licenses\z|Sessions\.TerminateSession\z)/
      # Forbidden privileges every host has, always asked about, whatever its own list says (review R98-2).
      KNOWN_FORBIDDEN = %w[Authorization.ModifyPermissions Authorization.ModifyRoles Host.Config.Settings Host.Config.Network Host.Config.Storage
                           Global.Settings Global.Licenses Sessions.TerminateSession].freeze
      HOLDS = "Holds the privileges the console needs to manage instances".freeze
      LIMITED = "Can't change the host's configuration or its permissions".freeze
      NO_ACCESS_ROLE = "-5"
      NS = { "soapenv" => "http://schemas.xmlsoap.org/soap/envelope/", "vim25" => "urn:vim25" }.freeze

      # For the worker, before a volume is detached: whether the account may take disks off the instance called name, read
      # the way (WAYS) the last passing Test saw work. true, false, or nil when it can't be told now. Never raises.
      def remove_disk?(way, name)
        content = signed_in
        manager, root = content.values_at(:authorization_manager, :root)
        return instance_role(manager, name)&.include?(REMOVE_DISK) if way == "instance"

        held = held_privileges(manager, root)
        @way == way ? remove_disk_in(held) : nil
      rescue Stop, Http::Unreachable
        nil
      ensure
        logout(@session_manager) if @cookie
      end

      private

      def http = @http ||= Http.new(pin: @settings["certificate_sha256"], pinnable: true, beat: @beat)

      def checks
        content = signed_in
        passed("Signed in as #{@settings['user']}")
        privileges(content[:authorization_manager], content[:root])
      ensure
        logout(@session_manager) if @cookie
      end

      # The host's managers the checks ask, once signed in to it.
      def signed_in
        content = soap("<vim25:RetrieveServiceContent><vim25:_this type=\"ServiceInstance\">ServiceInstance</vim25:_this></vim25:RetrieveServiceContent>")
        about = content.at_xpath("//vim25:about/vim25:fullName", NS)&.text
        passed("Reached #{@settings['server']}#{" (#{about})" if about}#{', its certificate the pinned one' if @settings['certificate_sha256']}")
        stop("Signs in as root: use a dedicated account with only the privileges Terraform needs (NFR-1)") if @settings["user"].casecmp?("root")

        @session_manager = content.at_xpath("//vim25:sessionManager", NS)&.text
        login(@session_manager)
        @property_collector = content.at_xpath("//vim25:propertyCollector", NS)&.text
        @search_index = content.at_xpath("//vim25:searchIndex", NS)&.text
        { authorization_manager: content.at_xpath("//vim25:authorizationManager", NS)&.text, root: content.at_xpath("//vim25:rootFolder", NS)&.text }
      end

      def login(session_manager)
        @cookie = nil
        response = raw_soap("<vim25:Login><vim25:_this type=\"SessionManager\">#{x(session_manager)}</vim25:_this><vim25:userName>#{x(@settings['user'])}</vim25:userName><vim25:password>#{x(@credential)}</vim25:password></vim25:Login>")
        stop("The host refused the sign-in: #{fault(response)}") unless response.ok?
        @cookie = response.header("set-cookie").to_s[/vmware_soap_session="?[^";]+"?/]
        secret("vsphere_session", @cookie&.split("=", 2)&.last&.delete('"'))
        @session_key = Nokogiri::XML(response.body).at_xpath("//vim25:returnval/vim25:key", NS)&.text
        secret("vsphere_session_key", @session_key)
      end

      def privileges(authorization_manager, root)
        held = held_privileges(authorization_manager, root)
        missing = self.class::NEEDED - held
        missing.empty? ? passed(self.class::HOLDS) : failed("Lacks privileges Terraform needs: #{missing.join(', ')}")
        volumes_held(held) if self.class::VOLUMES.any?
        extra = held.grep(self.class::FORBIDDEN)
        extra.empty? ? passed(self.class::LIMITED) : failed("Has more access than it needs: #{extra.first(8).join(', ')}#{' and more' if extra.size > 8} (NFR-1)")
        remove_disk(authorization_manager, held) if self.class::REMOVE_DISK
      end

      def volumes_held(held)
        missing = self.class::VOLUMES.except(*held)
        return passed("Holds what volumes need: #{self.class::VOLUMES.values.to_sentence}") if missing.empty?

        failed("Lacks what volumes need: #{missing.map { |id, name| "#{name} (#{id})" }.join(', ')}. New volumes, Grow and an unattached volume's size need them")
      end

      # Whether a volume can be taken off its instance, by the surest way that works on this host. Kept with the result, so
      # Detach asks the same way (Integrations::RemoveDisk). A role read from an instance counts only when it agrees that the
      # account has what this test found it to have: an answer that doesn't is no answer. When the two differ on this
      # privilege itself, neither is believed.
      def remove_disk(manager, held)
        role = instance_role(manager)
        role = nil unless role && (self.class::NEEDED & held - role).empty? && (self.class::NEEDED & held).any?
        way = role ? "instance" : @way
        asked = remove_disk_in(held)
        found = role ? role.include?(REMOVE_DISK) : asked
        differ = !asked.nil? && found != asked
        found = nil if differ
        fields = { "remove_disk" => { "held" => { true => "yes", false => "no" }.fetch(found, "unknown"), "way" => way } }
        said = "as #{WAYS.fetch(way)} #{way == 'instance' ? 'says' : 'say'}"
        case found
        when true then passed("Can take a volume off an instance: holds Virtual machine > Change Configuration > Remove disk (#{REMOVE_DISK}), #{said}", fields)
        when false then optional_failed("Can't take a volume off an instance: lacks Virtual machine > Change Configuration > Remove disk (#{REMOVE_DISK}), #{said}. Only Detach needs it", fields)
        else
          why = differ ? "#{WAYS.fetch('instance')} and #{WAYS.fetch(@way)} say different things" : "a group on the host has that privilege, and whether the account is in it can't be read"
          optional_failed("Couldn't tell whether it can take a volume off an instance (#{REMOVE_DISK}): #{why}", fields)
        end
      end

      # From what held_privileges found. The roles of the account alone can't say no while a group has it.
      def remove_disk_in(held)
        return true if held.include?(REMOVE_DISK)

        @way == "roles" && @group_removes_disks ? nil : false
      end

      # The privileges of the roles this session has on an instance, its groups' included (ManagedEntity.effectiveRole); the
      # one called name, else the first the host lists. nil when there is none, or the host won't say: a question of its own,
      # which never stops the test.
      def instance_role(manager, name = nil)
        folder = "ha-datacenter/vm"
        vm = name ? found("#{folder}/#{name}") : first_instance(found(folder))
        return nil unless vm

        ids = property_values("VirtualMachine", vm, "effectiveRole")
        listed = raw_soap(properties_request("AuthorizationManager", manager, "roleList"))
        roles = listed.ok? ? roles_in(Nokogiri::XML(listed.body)) : {}
        return nil if ids.empty? || ids.any? { !roles.key?(_1) } # one it doesn't know could be anything

        ids.flat_map { roles.fetch(_1) }.uniq
      rescue Http::Unreachable
        nil
      end

      def found(inventory_path)
        answer = raw_soap("<vim25:FindByInventoryPath><vim25:_this type=\"SearchIndex\">#{x(@search_index)}</vim25:_this><vim25:inventoryPath>#{x(inventory_path)}</vim25:inventoryPath></vim25:FindByInventoryPath>")
        Nokogiri::XML(answer.body).at_xpath("//vim25:returnval", NS)&.text.presence if answer.ok?
      end

      def first_instance(folder)
        return nil unless folder

        answer = raw_soap(properties_request("Folder", folder, "childEntity"))
        Nokogiri::XML(answer.body).xpath("//vim25:ManagedObjectReference", NS).find { _1["type"] == "VirtualMachine" }&.text if answer.ok?
      end

      # A list's numbers; none when the host refuses to say.
      def property_values(type, object, path)
        answer = raw_soap(properties_request(type, object, path))
        answer.ok? ? Nokogiri::XML(answer.body).xpath("//vim25:propSet[vim25:name='#{path}']/vim25:val/*", NS).map(&:text) : []
      end

      # The account's privileges on the host's root folder, by the first method the host supports (@way, as WAYS has it).
      def held_privileges(manager, root)
        @way = "account"
        fetched = raw_soap("<vim25:FetchUserPrivilegeOnEntities><vim25:_this type=\"AuthorizationManager\">#{x(manager)}</vim25:_this><vim25:entities type=\"Folder\">#{x(root)}</vim25:entities><vim25:userName>#{x(@settings['user'])}</vim25:userName></vim25:FetchUserPrivilegeOnEntities>")
        return Nokogiri::XML(fetched.body).xpath("//vim25:privileges", NS).map(&:text) if fetched.ok?
        stop("The host answered #{fault(fetched)}") unless not_supported?(fetched)

        # Without the host's list the forbidden privileges it names can't be asked about: stop rather than pass (R98-2).
        listed = privilege_list(manager)
        stop("Couldn't read the host's list of privileges, so what this account must not have can't be checked") if listed.empty?
        @way = "session"
        asked = (self.class::NEEDED + self.class::VOLUMES.keys + [ *self.class::REMOVE_DISK ] + self.class::KNOWN_FORBIDDEN + listed.grep(self.class::FORBIDDEN)).uniq
        answer = raw_soap("<vim25:HasPrivilegeOnEntity><vim25:_this type=\"AuthorizationManager\">#{x(manager)}</vim25:_this><vim25:entity type=\"Folder\">#{x(root)}</vim25:entity><vim25:sessionId>#{x(@session_key)}</vim25:sessionId>#{asked.map { "<vim25:privId>#{x(_1)}</vim25:privId>" }.join}</vim25:HasPrivilegeOnEntity>")
        if answer.ok?
          granted = Nokogiri::XML(answer.body).xpath("//vim25:returnval", NS).map { _1.text == "true" }
          stop("The host answered for #{granted.size} of the #{asked.size} privileges asked about") unless granted.size == asked.size # R98-5
          passed("Read this session's privileges on the host's root folder (it doesn't support FetchUserPrivilegeOnEntities)")
          return asked.zip(granted).select(&:last).map(&:first)
        end
        # A host that can't answer per session, or won't for this account, may still show its permissions (R98-4).
        stop("The host answered #{fault(answer)}") unless not_supported?(answer) || no_permission?(answer)

        @way = "roles"
        role_privileges(manager, root)
      end

      # Every privilege the host knows, to ask about the forbidden ones by name.
      def privilege_list(manager) = properties("AuthorizationManager", manager, "privilegeList").xpath("//vim25:privId", NS).map(&:text)

      # The privileges of the roles granted to this account on the root folder, directly or inherited. A direct No Access
      # overrides the rest (R98-6). Group membership can't be read here, so a group that grants forbidden privileges
      # fails the check instead of passing unseen (R98-1).
      def role_privileges(manager, root)
        doc = soap("<vim25:RetrieveEntityPermissions><vim25:_this type=\"AuthorizationManager\">#{x(manager)}</vim25:_this><vim25:entity type=\"Folder\">#{x(root)}</vim25:entity><vim25:inherited>true</vim25:inherited></vim25:RetrieveEntityPermissions>")
        permissions = doc.xpath("//vim25:returnval", NS).map do |permission|
          { principal: permission.at_xpath("vim25:principal", NS)&.text.to_s, group: permission.at_xpath("vim25:group", NS)&.text == "true",
            role: permission.at_xpath("vim25:roleId", NS)&.text }
        end
        roles = roles_in(properties("AuthorizationManager", manager, "roleList"))
        @group_removes_disks = permissions.any? { _1[:group] && roles.fetch(_1[:role], []).include?(REMOVE_DISK) }

        groups = permissions.select { _1[:group] }.filter_map do |permission|
          forbidden = roles.fetch(permission[:role], []).grep(self.class::FORBIDDEN)
          "#{permission[:principal]} (#{forbidden.first(3).join(', ')}#{', …' if forbidden.size > 3})" if forbidden.any?
        end
        if groups.any?
          failed("Groups on the host have more access than this account should, and membership can't be checked here: #{groups.join('; ')}. " \
                 "Grant the console's role to the account directly, and keep it out of those groups (NFR-1)")
        end
        passed("Read the roles granted to #{@settings['user']} directly on the host's root folder (it can't answer for a session)")

        mine = permissions.reject { _1[:group] }.select { same_account?(_1[:principal]) }
        return [] if mine.any? { _1[:role] == NO_ACCESS_ROLE }

        mine.flat_map { roles.fetch(_1[:role], []) }.uniq
      end

      # { role id => its privileges }.
      def roles_in(doc) = doc.xpath("//vim25:AuthorizationRole", NS).to_h { [ _1.at_xpath("vim25:roleId", NS)&.text, _1.xpath("vim25:privilege", NS).map(&:text) ] }

      # The same account in either form, DOMAIN\user or user@domain, any case; where both name a domain it must agree (R98-3).
      def same_account?(principal)
        (name, domain), (mine, my_domain) = account_parts(principal), account_parts(@settings["user"])
        name == mine && (domain.nil? || my_domain.nil? || domain == my_domain)
      end

      def account_parts(name)
        name = name.to_s.strip.downcase
        return name.split("\\", 2).reverse if name.include?("\\")
        return name.split("@", 2) if name.include?("@")

        [ name, nil ]
      end

      def properties(type, object, path) = soap(properties_request(type, object, path))

      def properties_request(type, object, path)
        "<vim25:RetrievePropertiesEx><vim25:_this type=\"PropertyCollector\">#{x(@property_collector)}</vim25:_this><vim25:specSet><vim25:propSet><vim25:type>#{x(type)}</vim25:type><vim25:pathSet>#{x(path)}</vim25:pathSet></vim25:propSet><vim25:objectSet><vim25:obj type=\"#{x(type)}\">#{x(object)}</vim25:obj></vim25:objectSet></vim25:specSet><vim25:options/></vim25:RetrievePropertiesEx>"
      end

      def not_supported?(response) = response.status == 500 && fault(response).match?(/not supported|NotSupported|NotImplemented/i)

      def no_permission?(response) = response.status == 500 && fault(response).match?(/NoPermission|Permission to perform this operation was denied/i)

      def logout(session_manager)
        raw_soap("<vim25:Logout><vim25:_this type=\"SessionManager\">#{x(session_manager)}</vim25:_this></vim25:Logout>")
      rescue Http::Unreachable
        nil
      end

      def soap(body)
        response = raw_soap(body)
        stop("The host answered #{fault(response)}") unless response.ok?
        Nokogiri::XML(response.body)
      end

      def raw_soap(body)
        envelope = %(<?xml version="1.0" encoding="UTF-8"?><soapenv:Envelope xmlns:soapenv="#{NS['soapenv']}" xmlns:vim25="urn:vim25"><soapenv:Body>#{body}</soapenv:Body></soapenv:Envelope>)
        headers = { "Content-Type" => "text/xml; charset=utf-8", "SOAPAction" => "urn:vim25/6.5", "Accept" => "text/xml" }
        headers["Cookie"] = @cookie if @cookie
        http.post("https://#{@settings['server']}/sdk", body: envelope, headers:)
      end

      def fault(response)
        text = Nokogiri::XML(response.body).at_xpath("//faultstring")&.text
        [ "HTTP #{response.status}", text.presence&.first(200) ].compact.join(": ")
      end

      def x(value) = ERB::Util.html_escape(value.to_s)
    end
  end
end
