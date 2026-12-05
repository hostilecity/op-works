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
      NEEDED = %w[VirtualMachine.Inventory.Create VirtualMachine.Inventory.Delete VirtualMachine.Config.AddNewDisk
                  VirtualMachine.Interact.PowerOn Datastore.AllocateSpace Network.Assign Resource.AssignVMToPool].freeze
      FORBIDDEN = /\A(?:Host\.Config\.|Authorization\.|Global\.Settings\z|Global\.Licenses\z|Sessions\.TerminateSession\z)/
      NS = { "soapenv" => "http://schemas.xmlsoap.org/soap/envelope/", "vim25" => "urn:vim25" }.freeze

      private

      def http = @http ||= Http.new(pin: @settings["certificate_sha256"], beat: @beat)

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
        missing = NEEDED - held
        missing.empty? ? passed("Holds the privileges Terraform needs to manage VMs") : failed("Lacks privileges Terraform needs: #{missing.join(', ')}")
        extra = held.grep(FORBIDDEN)
        extra.empty? ? passed("Can't change the host's configuration or its permissions") : failed("Has more access than it needs: #{extra.first(8).join(', ')}#{' and more' if extra.size > 8} (NFR-1)")
      end

      # The account's privileges on the host's root folder, by the first method the host supports.
      def held_privileges(manager, root)
        fetched = raw_soap("<vim25:FetchUserPrivilegeOnEntities><vim25:_this type=\"AuthorizationManager\">#{x(manager)}</vim25:_this><vim25:entities type=\"Folder\">#{x(root)}</vim25:entities><vim25:userName>#{x(@settings['user'])}</vim25:userName></vim25:FetchUserPrivilegeOnEntities>")
        return Nokogiri::XML(fetched.body).xpath("//vim25:privileges", NS).map(&:text) if fetched.ok?
        stop("The host answered #{fault(fetched)}") unless not_supported?(fetched)

        asked = (NEEDED + privilege_list(manager).grep(FORBIDDEN)).uniq
        answer = raw_soap("<vim25:HasPrivilegeOnEntity><vim25:_this type=\"AuthorizationManager\">#{x(manager)}</vim25:_this><vim25:entity type=\"Folder\">#{x(root)}</vim25:entity><vim25:sessionId>#{x(@session_key)}</vim25:sessionId>#{asked.map { "<vim25:privId>#{x(_1)}</vim25:privId>" }.join}</vim25:HasPrivilegeOnEntity>")
        if answer.ok?
          granted = Nokogiri::XML(answer.body).xpath("//vim25:returnval", NS).map { _1.text == "true" }
          return asked.zip(granted).select(&:last).map(&:first) if granted.size == asked.size
        end
        stop("The host answered #{fault(answer)}") unless answer.ok? || not_supported?(answer)

        role_privileges(manager, root)
      end

      # Every privilege the host knows, to ask about the forbidden ones by name.
      def privilege_list(manager) = properties("AuthorizationManager", manager, "privilegeList").xpath("//vim25:privId", NS).map(&:text)

      # The privileges of the roles granted to this account on the root folder, directly or inherited.
      def role_privileges(manager, root)
        doc = soap("<vim25:RetrieveEntityPermissions><vim25:_this type=\"AuthorizationManager\">#{x(manager)}</vim25:_this><vim25:entity type=\"Folder\">#{x(root)}</vim25:entity><vim25:inherited>true</vim25:inherited></vim25:RetrieveEntityPermissions>")
        user = @settings["user"].downcase
        roles = doc.xpath("//vim25:returnval", NS).select { _1.at_xpath("vim25:principal", NS)&.text.to_s.downcase.split("\\").last == user }
                   .map { _1.at_xpath("vim25:roleId", NS)&.text }
        properties("AuthorizationManager", manager, "roleList").xpath("//vim25:AuthorizationRole", NS)
          .select { roles.include?(_1.at_xpath("vim25:roleId", NS)&.text) }.flat_map { _1.xpath("vim25:privilege", NS).map(&:text) }.uniq
      end

      def properties(type, object, path)
        soap("<vim25:RetrievePropertiesEx><vim25:_this type=\"PropertyCollector\">#{x(@property_collector)}</vim25:_this><vim25:specSet><vim25:propSet><vim25:type>#{x(type)}</vim25:type><vim25:pathSet>#{x(path)}</vim25:pathSet></vim25:propSet><vim25:objectSet><vim25:obj type=\"#{x(type)}\">#{x(object)}</vim25:obj></vim25:objectSet></vim25:specSet><vim25:options/></vim25:RetrievePropertiesEx>")
      end

      def not_supported?(response) = response.status == 500 && fault(response).match?(/not supported|NotSupported|NotImplemented/i)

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
