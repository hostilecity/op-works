module Integrations
  # The worker's client for the OPNsense API calls a tenant needs that Terraform's provider can't make (ACCESS-SEGMENTS,
  # ADR 0021 section 5, "How it runs"): find a tenant's VLAN device, assign its interface with its gateway address, add
  # it to Kea's interface list, and undo all three. Only on the worker, with the OPNsense integration's key, whose user
  # needs "Interfaces: Assignments" for this (proved on 26.7.7 by ACCESS-SEGMENTS-SPIKE).
  #
  # Every call is limited to a tenant's own interface: an assignment described t_<tenant>, on a VLAN device, identified
  # optN. Nothing here can touch lan, wan or an interface made by hand, such as the cameras' (Refused before any write).
  # Callers run one at a time (the tenant job's concurrency limit), so a check and the write after it can't race.
  #
  # A retried run converges: an interface already as asked, a removal already done or a Kea list already right is
  # applied again (reconfigure), since a run that died after the save may never have applied it.
  class Opnsense
    NAME = /\At_[a-z][a-z0-9_]{0,33}\z/ # with a rail's posture (TenantRail)
    IDENTIFIER = /\Aopt\d{1,3}\z/
    DEVICE = /\Avlan\d{1,4}(\.\d{1,4})?\z/
    CIDR = %r{\A(\d{1,3}\.){3}\d{1,3}/\d{1,2}\z}

    # A refusal: the request isn't a tenant's, or OPNsense refused it. Retrying won't help.
    class Refused < StandardError; end
    # OPNsense refused the key for that endpoint (HTTP 401 or 403: a missing privilege) or doesn't have it (404: older
    # than 26.7). The fallback's hand step is for this.
    class Forbidden < Refused; end
    # OPNsense answered with an error that may pass (HTTP 5xx): worth retrying.
    class Unavailable < StandardError; end

    Assignment = Data.define(:identifier, :name, :device, :cidr, :locked) do
      def tenant? = NAME.match?(name) && DEVICE.match?(device) && IDENTIFIER.match?(identifier)
    end

    def initialize(settings:, credential:, beat: -> { })
      @url = settings.fetch("url")
      @http = Http.new(pin: settings["certificate_sha256"], pinnable: true, beat:)
      @auth = { "Authorization" => "Basic #{Base64.strict_encode64(credential.to_s)}" }
    end

    # The VLAN model's field names in vlan_settings/search_item, as read from the model and not yet confirmed on the
    # firewall: the parent interface, the tag and the device OPNsense named. When no row matches, vlan_keys holds the keys
    # the firewall did answer with, which the run logs, so the first real tenant shows the right names.
    VLAN_FIELDS = { parent: "if", tag: "tag", device: "vlanif" }.freeze

    attr_reader :vlan_keys

    # The VLAN device OPNsense made for parent and tag (it names them vlanNN), or nil.
    def vlan_device(parent:, tag:)
      found = rows("/api/interfaces/vlan_settings/search_item?current=1&rowCount=-1")
      row = found.find { _1[VLAN_FIELDS[:parent]] == parent && _1[VLAN_FIELDS[:tag]].to_s == tag.to_s }
      device = row && row[VLAN_FIELDS[:device]].to_s.presence
      return device if device && DEVICE.match?(device)

      @vlan_keys = found.flat_map { _1.is_a?(Hash) ? _1.keys : [] }.uniq.sort
      nil
    end

    # Every assignment, as OPNsense lists them.
    def assignments
      rows("/api/interfaces/assignment/search_item?current=1&rowCount=-1").map do |r|
        Assignment.new(identifier: r["identifier"].to_s, name: r["descr"].to_s, device: r["if"].to_s, cidr: r["ipaddr"].to_s, locked: r["lock"].to_s == "1")
      end
    end

    # The assignment described name, refused if more than one is.
    def assignment(name, all = assignments)
      found = all.select { _1.name == name }
      raise Refused, "#{found.size} interfaces are described #{name}: remove the extra ones in OPNsense" if found.size > 1

      found.first
    end

    # Assigns device as name with the gateway address cidr, enabled and static, then applies it. Returns its identifier.
    # Again for one already made as asked (a retried run), applies and returns it; one that differs is Refused.
    def assign!(device:, name:, cidr:)
      check!(name:, device:, cidr:)
      all = assignments
      if (found = assignment(name, all))
        raise Refused, "#{name} is assigned already, to #{found.device} with #{found.cidr.presence || 'no address'}, not #{device} with #{cidr}: fix or remove it in OPNsense" unless found.device == device && found.cidr == cidr

        tenant!(found)
        post("/api/interfaces/assignment/reconfigure", {})
        return found.identifier
      end
      if (other = all.find { _1.device == device })
        raise Refused, "#{device} is assigned already, as #{other.name}"
      end

      # 26.7.7 answers {"result":"saved","uuid":"opt5"}: the uuid is the identifier (spike, 2026-12-11). Read back anyway.
      answer = post("/api/interfaces/assignment/add_item", { interface: { if: device, descr: name, enable: "1", type4: "staticv4", ipaddr: cidr } })
      raise Refused, "OPNsense didn't save #{name}: #{answer['validations'] || answer['message'] || answer['result']}" unless answer["result"] == "saved"

      post("/api/interfaces/assignment/reconfigure", {})
      made = assignment(name) or raise Refused, "OPNsense saved #{name} but doesn't list it"
      tenant!(made).identifier
    end

    # Whether name is assigned as asked (the fallback's check after a hand step): [true, identifier], or [false, what differs].
    def verify(device:, name:, cidr:)
      check!(name:, device:, cidr:)
      found = assignment(name) or return [ false, "no interface is described #{name}" ]
      differs = [ ("its device is #{found.device}, not #{device}" if found.device != device), ("its address is #{found.cidr.presence || 'unset'}, not #{cidr}" if found.cidr != cidr),
                  ("its identifier is #{found.identifier}, not optN" unless IDENTIFIER.match?(found.identifier)) ].compact
      differs.empty? ? [ true, found.identifier ] : [ false, differs.to_sentence ]
    end

    # The fallback's check of an assignment the owner made by hand, for a key that can't read assignments (Forbidden):
    # the interfaces overview (Status: Interfaces, a read). Its field names (identifier, description, device, and ipv4
    # as address and subnetbits) are as the overview's API returns them and not yet confirmed on the firewall.
    # [true, nil] when identifier is the interface described name with the address, [false, what differs]; Forbidden when
    # the key can't read this either.
    def check_overview(identifier:, name:, cidr:)
      check_name!(name)
      raise Refused, "#{identifier.inspect} isn't an optN identifier" unless IDENTIFIER.match?(identifier.to_s)

      found = rows("/api/interfaces/overview/interfaces_info?current=1&rowCount=-1").find { _1["identifier"].to_s == identifier }
      return [ false, "OPNsense lists no interface #{identifier}" ] unless found

      addresses = Array(found["ipv4"]).filter_map { _1.is_a?(Hash) ? "#{_1['ipaddr']}/#{_1['subnetbits']}" : nil }
      differs = [ ("#{identifier} is described #{found['description'].to_s.presence || 'nothing'}, not #{name}" if found["description"].to_s != name),
                  ("#{identifier}'s address is #{addresses.join(', ').presence || 'unset'}, not #{cidr}" unless addresses.include?(cidr)) ].compact
      differs.empty? ? [ true, nil ] : [ false, differs.to_sentence ]
    end

    # Removes a tenant's assignment: clears its lock (add_item sets one), deletes it and applies. For one already gone,
    # applies again and returns false.
    def unassign!(name:)
      check_name!(name)
      found = assignment(name)
      unless found
        post("/api/interfaces/assignment/reconfigure", {})
        return false
      end
      tenant!(found)
      if found.locked
        unlocked = post("/api/interfaces/assignment/set_item/#{found.identifier}", { interface: { lock: "0" } })
        raise Refused, "OPNsense didn't unlock #{name}: #{unlocked['validations'] || unlocked['message'] || unlocked['result']}" unless unlocked["result"] == "saved"
      end
      answer = post("/api/interfaces/assignment/del_item/#{found.identifier}", {})
      raise Refused, "OPNsense didn't remove #{name}: #{answer['message'] || answer['result']}" unless answer["result"] == "deleted"

      post("/api/interfaces/assignment/reconfigure", {})
      true
    end

    # Kea's interface list holds the hand-made interfaces too: read it, add or remove only the tenant's interface, write it
    # back, and apply. name is the tenant's (t_<tenant>); its identifier is looked up, never taken on trust.
    def kea_serve!(name:) = kea_interfaces!(name) { |list, id| list | [ id ] }

    # Takes the tenant's interface out of Kea's list. false when no interface is described name: nothing to stop serving.
    def kea_stop!(name:)
      check_name!(name)
      return false unless assignment(name)

      kea_interfaces!(name) { |list, id| list - [ id ] }
    end

    # The checks after an unassignment by hand (ACCESS-SEGMENTS part 5), for a key that can't read assignments: whether
    # the interfaces overview still lists one described name (Forbidden when the key can't read it either) ...
    def overview_lists?(name)
      check_name!(name)
      rows("/api/interfaces/overview/interfaces_info?current=1&rowCount=-1").any? { _1["description"].to_s == name }
    end

    # ... and whether Kea's interface list still holds identifier (Forbidden when the key can't read Kea's settings).
    def kea_serves?(identifier)
      raise Refused, "#{identifier.inspect} isn't an optN identifier" unless IDENTIFIER.match?(identifier.to_s)

      general = get("/api/kea/dhcpv4/get").dig("dhcpv4", "general") or raise Refused, "OPNsense's Kea settings had no general section"
      general.fetch("interfaces", {}).any? { |id, v| id == identifier && v.is_a?(Hash) && v["selected"].to_s == "1" }
    end

    private

    def kea_interfaces!(name)
      check_name!(name)
      found = assignment(name) or raise Refused, "no interface is described #{name}"
      identifier = tenant!(found).identifier
      general = get("/api/kea/dhcpv4/get").dig("dhcpv4", "general") or raise Refused, "OPNsense's Kea settings had no general section"
      before = general.fetch("interfaces", {}).select { |_, v| v.is_a?(Hash) && v["selected"].to_s == "1" }.keys
      after = yield(before, identifier)
      unless after.sort == before.sort
        answer = post("/api/kea/dhcpv4/set", { dhcpv4: { general: { interfaces: after.join(",") } } })
        raise Refused, "OPNsense didn't save Kea's interfaces: #{answer['validations'] || answer['result']}" unless answer["result"] == "saved"
      end
      post("/api/kea/service/reconfigure", {})
      after.sort != before.sort
    end

    def tenant!(found)
      return found if found.tenant?

      raise Refused, "#{found.identifier} (#{found.name}, #{found.device}) isn't a tenant's interface: the console never changes another"
    end

    def check_name!(name)
      raise Refused, "#{name.inspect} isn't a tenant's interface name (t_<tenant>)" unless NAME.match?(name.to_s)
    end

    def check!(name:, device:, cidr:)
      check_name!(name)
      raise Refused, "#{device.inspect} isn't a VLAN device" unless DEVICE.match?(device.to_s)
      raise Refused, "#{cidr.inspect} isn't an address/prefix" unless CIDR.match?(cidr.to_s)
    end

    def rows(path)
      rows = get(path)["rows"]
      raise Refused, "OPNsense's answer for #{path.split('?').first} had no rows" unless rows.is_a?(Array)

      rows
    end

    # GETs carry no Content-Type: OPNsense answers 400 "Invalid JSON syntax" to a GET that claims a JSON body (spike).
    def get(path) = answer(@http.get("#{@url}#{path}", headers: @auth), path)

    def post(path, body) = answer(@http.post("#{@url}#{path}", body: body.to_json, headers: @auth.merge("Content-Type" => "application/json")), path)

    def answer(response, path)
      endpoint = path.split("?").first
      raise Forbidden, "OPNsense refused the key for #{endpoint} (HTTP #{response.status}): its user needs Interfaces: Assignments" if [ 401, 403 ].include?(response.status)
      raise Forbidden, "OPNsense has no #{endpoint} (HTTP 404): it's older than 26.7, or the API moved" if response.status == 404
      raise Unavailable, "OPNsense answered HTTP #{response.status} for #{endpoint}" if response.status >= 500
      raise Refused, "OPNsense answered HTTP #{response.status} for #{endpoint}" unless response.ok?

      JSON.parse(response.body.to_s).then { _1.is_a?(Hash) ? _1 : raise(Refused, "OPNsense's answer for #{endpoint} isn't an object") }
    rescue JSON::ParserError
      raise Refused, "OPNsense's answer for #{endpoint} isn't JSON"
    end
  end
end
