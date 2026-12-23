module Integrations
  module Checks
    # A standalone ESXi host through its vSphere SOAP API (/sdk): signs in, refuses root, and reads the account's own
    # privileges on the host's root folder. It must hold what Terraform needs to manage VMs and nothing that changes the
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
      FORBIDDEN = /\A(?:Host\.Config\.|Authorization\.|Global\.Settings\z|Global\.Licenses\z|Sessions\.TerminateSession\z)/
      # Forbidden privileges every host has, always asked about, whatever its own list says (review R98-2).
      KNOWN_FORBIDDEN = %w[Authorization.ModifyPermissions Authorization.ModifyRoles Host.Config.Settings Host.Config.Network Host.Config.Storage
                           Global.Settings Global.Licenses Sessions.TerminateSession].freeze
      HOLDS = "Holds the privileges Terraform needs to manage VMs".freeze
      LIMITED = "Can't change the host's configuration or its permissions".freeze
      NO_ACCESS_ROLE = "-5"
      NS = { "soapenv" => "http://schemas.xmlsoap.org/soap/envelope/", "vim25" => "urn:vim25" }.freeze

      private

      def http = @http ||= Http.new(pin: @settings["certificate_sha256"], pinnable: true, beat: @beat)

      def checks
        content = soap("<vim25:RetrieveServiceContent><vim25:_this type=\"ServiceInstance\">ServiceInstance</vim25:_this></vim25:RetrieveServiceContent>")
        about = content.at_xpath("//vim25:about/vim25:fullName", NS)&.text
        passed("Reached #{@settings['server']}#{" (#{about})" if about}#{', its certificate the pinned one' if @settings['certificate_sha256']}")
        stop("Signs in as root: use a dedicated account with only the privileges Terraform needs (NFR-1)") if @settings["user"].casecmp?("root")

        session_manager = content.at_xpath("//vim25:sessionManager", NS)&.text
        login(session_manager)
        passed("Signed in as #{@settings['user']}")
        @property_collector = content.at_xpath("//vim25:propertyCollector", NS)&.text
        privileges(content.at_xpath("//vim25:authorizationManager", NS)&.text, content.at_xpath("//vim25:rootFolder", NS)&.text)
      ensure
        logout(session_manager) if @cookie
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
      end

      def volumes_held(held)
        missing = self.class::VOLUMES.except(*held)
        return passed("Holds what volumes need: #{self.class::VOLUMES.values.to_sentence}") if missing.empty?

        failed("Lacks what volumes need: #{missing.map { |id, name| "#{name} (#{id})" }.join(', ')}. New volumes, Grow and an unattached volume's size need them")
      end

      # The account's privileges on the host's root folder, by the first method the host supports.
      def held_privileges(manager, root)
        fetched = raw_soap("<vim25:FetchUserPrivilegeOnEntities><vim25:_this type=\"AuthorizationManager\">#{x(manager)}</vim25:_this><vim25:entities type=\"Folder\">#{x(root)}</vim25:entities><vim25:userName>#{x(@settings['user'])}</vim25:userName></vim25:FetchUserPrivilegeOnEntities>")
        return Nokogiri::XML(fetched.body).xpath("//vim25:privileges", NS).map(&:text) if fetched.ok?
        stop("The host answered #{fault(fetched)}") unless not_supported?(fetched)

        # Without the host's list the forbidden privileges it names can't be asked about: stop rather than pass (R98-2).
        listed = privilege_list(manager)
        stop("Couldn't read the host's list of privileges, so what this account must not have can't be checked") if listed.empty?
        asked = (self.class::NEEDED + self.class::VOLUMES.keys + self.class::KNOWN_FORBIDDEN + listed.grep(self.class::FORBIDDEN)).uniq
        answer = raw_soap("<vim25:HasPrivilegeOnEntity><vim25:_this type=\"AuthorizationManager\">#{x(manager)}</vim25:_this><vim25:entity type=\"Folder\">#{x(root)}</vim25:entity><vim25:sessionId>#{x(@session_key)}</vim25:sessionId>#{asked.map { "<vim25:privId>#{x(_1)}</vim25:privId>" }.join}</vim25:HasPrivilegeOnEntity>")
        if answer.ok?
          granted = Nokogiri::XML(answer.body).xpath("//vim25:returnval", NS).map { _1.text == "true" }
          stop("The host answered for #{granted.size} of the #{asked.size} privileges asked about") unless granted.size == asked.size # R98-5
          passed("Read this session's privileges on the host's root folder (it doesn't support FetchUserPrivilegeOnEntities)")
          return asked.zip(granted).select(&:last).map(&:first)
        end
        # A host that can't answer per session, or won't for this account, may still show its permissions (R98-4).
        stop("The host answered #{fault(answer)}") unless not_supported?(answer) || no_permission?(answer)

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
        roles = properties("AuthorizationManager", manager, "roleList").xpath("//vim25:AuthorizationRole", NS)
                  .to_h { [ _1.at_xpath("vim25:roleId", NS)&.text, _1.xpath("vim25:privilege", NS).map(&:text) ] }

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

      def properties(type, object, path)
        soap("<vim25:RetrievePropertiesEx><vim25:_this type=\"PropertyCollector\">#{x(@property_collector)}</vim25:_this><vim25:specSet><vim25:propSet><vim25:type>#{x(type)}</vim25:type><vim25:pathSet>#{x(path)}</vim25:pathSet></vim25:propSet><vim25:objectSet><vim25:obj type=\"#{x(type)}\">#{x(object)}</vim25:obj></vim25:objectSet></vim25:specSet><vim25:options/></vim25:RetrievePropertiesEx>")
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
