module Integrations
  module Checks
    # A standalone ESXi host through its vSphere SOAP API (/sdk): signs in, refuses root, and reads the account's own
    # privileges on the host's root folder. It must hold what Terraform needs to manage VMs and nothing that changes the
    # host's configuration or its permissions (NFR-1). A standalone host has no folders or pools to fence.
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
      end

      def privileges(authorization_manager, root)
        doc = soap("<vim25:FetchUserPrivilegeOnEntities><vim25:_this type=\"AuthorizationManager\">#{x(authorization_manager)}</vim25:_this><vim25:entities type=\"Folder\">#{x(root)}</vim25:entities><vim25:userName>#{x(@settings['user'])}</vim25:userName></vim25:FetchUserPrivilegeOnEntities>")
        held = doc.xpath("//vim25:privileges", NS).map(&:text)
        missing = NEEDED - held
        missing.empty? ? passed("Holds the privileges Terraform needs to manage VMs") : failed("Lacks privileges Terraform needs: #{missing.join(', ')}")
        extra = held.grep(FORBIDDEN)
        extra.empty? ? passed("Can't change the host's configuration or its permissions") : failed("Has more access than it needs: #{extra.first(8).join(', ')}#{' and more' if extra.size > 8} (NFR-1)")
      end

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
