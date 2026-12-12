module Integrations
  # The worker's client for the OPNsense API calls a tenant needs that Terraform's provider can't make (ACCESS-SEGMENTS,
  # ADR 0021 section 5, "How it runs"): find a tenant's VLAN device, assign its interface with its gateway address, add
  # it to Kea's interface list, and undo all three. Only on the worker, with the OPNsense integration's key, whose user
  # needs "Interfaces: Assignments" for this (proved on 26.7.7 by ACCESS-SEGMENTS-SPIKE).
  #
  # Every call is limited to a tenant's own interface: an assignment described t_<project> on a VLAN device, identified
  # optN. Nothing here can touch lan, wan or an interface made by hand (Refused before any request is sent).
  class Opnsense
    NAME = /\At_[a-z][a-z0-9_]{0,23}\z/
    IDENTIFIER = /\Aopt\d{1,3}\z/
    DEVICE = /\Avlan\d{1,4}(\.\d{1,4})?\z/
    CIDR = %r{\A(\d{1,3}\.){3}\d{1,3}/\d{1,2}\z}

    class Refused < StandardError; end

    Assignment = Data.define(:identifier, :name, :device, :cidr, :locked)

    def initialize(settings:, credential:, beat: -> { })
      @url = settings.fetch("url")
      @http = Http.new(pin: settings["certificate_sha256"], beat:)
      @auth = { "Authorization" => "Basic #{Base64.strict_encode64(credential.to_s)}", "Content-Type" => "application/json" }
    end

    # The VLAN device OPNsense made for parent and tag (it names them vlanNN), or nil.
    def vlan_device(parent:, tag:)
      row = rows("/api/interfaces/vlan_settings/search_item?current=1&rowCount=-1").find { _1["if"] == parent && _1["tag"].to_s == tag.to_s }
      row && row["vlanif"].to_s.presence
    end

    # Every assignment, as OPNsense lists them.
    def assignments
      rows("/api/interfaces/assignment/search_item?current=1&rowCount=-1").map do |r|
        Assignment.new(identifier: r["identifier"].to_s, name: r["descr"].to_s, device: r["if"].to_s, cidr: r["ipaddr"].to_s, locked: r["lock"].to_s == "1")
      end
    end

    def assignment(name) = assignments.find { _1.name == name }

    # Assigns device as name with the gateway address cidr, enabled and static, then applies it. Returns its identifier.
    # Again for one already made as asked (a retried run), returns it; one that differs is Refused, never changed.
    def assign!(device:, name:, cidr:)
      check!(name:, device:, cidr:)
      if (found = assignment(name))
        return found.identifier if found.device == device && found.cidr == cidr

        raise Refused, "#{name} is assigned already, to #{found.device} with #{found.cidr.presence || 'no address'}, not #{device} with #{cidr}: fix or remove it in OPNsense"
      end
      raise Refused, "#{device} is assigned already, as #{assignments.find { _1.device == device }&.name}" if assignments.any? { _1.device == device }

      answer = post("/api/interfaces/assignment/add_item", { interface: { if: device, descr: name, enable: "1", type4: "staticv4", ipaddr: cidr } })
      identifier = answer["uuid"].to_s
      raise Refused, "OPNsense didn't save #{name}: #{answer['validations'] || answer['result']}" unless answer["result"] == "saved" && IDENTIFIER.match?(identifier)

      post("/api/interfaces/assignment/reconfigure", {})
      identifier
    end

    # Whether name is assigned as asked (the fallback's check after a hand step), and what differs if not.
    def verify(device:, name:, cidr:)
      found = assignment(name) or return [ false, "no interface is described #{name}" ]
      differs = [ ("its device is #{found.device}, not #{device}" if found.device != device), ("its address is #{found.cidr.presence || 'unset'}, not #{cidr}" if found.cidr != cidr) ].compact
      differs.empty? ? [ true, found.identifier ] : [ false, differs.to_sentence ]
    end

    # Removes a tenant's assignment: clears its lock (add_item sets one), deletes it and applies. Nothing to do for one
    # that's gone. Only a tenant's own: identifier optN, described t_<project>.
    def unassign!(name:)
      found = assignment(name) or return false
      check_identifier!(found.identifier)
      post("/api/interfaces/assignment/set_item/#{found.identifier}", { interface: { lock: "0" } }) if found.locked
      answer = post("/api/interfaces/assignment/del_item/#{found.identifier}", {})
      raise Refused, "OPNsense didn't remove #{name}: #{answer['result']}" unless answer["result"] == "deleted"

      post("/api/interfaces/assignment/reconfigure", {})
      true
    end

    # Kea's interface list holds the hand-made interfaces too: read it, add or remove only identifier, and write it back.
    def kea_serve!(identifier) = kea_interfaces!(identifier) { |list| list | [ identifier ] }

    def kea_stop!(identifier) = kea_interfaces!(identifier) { |list| list - [ identifier ] }

    private

    def kea_interfaces!(identifier)
      check_identifier!(identifier)
      general = get("/api/kea/dhcpv4/get").dig("dhcpv4", "general") or raise Refused, "OPNsense's Kea settings had no general section"
      before = general.fetch("interfaces", {}).select { |_, v| v.is_a?(Hash) && v["selected"].to_s == "1" }.keys
      after = yield(before)
      return false if after.sort == before.sort

      answer = post("/api/kea/dhcpv4/set", { dhcpv4: { general: { interfaces: after.join(",") } } })
      raise Refused, "OPNsense didn't save Kea's interfaces: #{answer['validations'] || answer['result']}" unless answer["result"] == "saved"

      post("/api/kea/service/reconfigure", {})
      true
    end

    def check!(name:, device:, cidr:)
      raise Refused, "#{name.inspect} isn't a tenant's interface name (t_<project>)" unless NAME.match?(name.to_s)
      raise Refused, "#{device.inspect} isn't a VLAN device" unless DEVICE.match?(device.to_s)
      raise Refused, "#{cidr.inspect} isn't an address/prefix" unless CIDR.match?(cidr.to_s)
    end

    def check_identifier!(identifier)
      raise Refused, "#{identifier.inspect} isn't a tenant's interface (optN): the console never changes another" unless IDENTIFIER.match?(identifier.to_s)
    end

    def rows(path)
      rows = get(path)["rows"]
      raise Refused, "OPNsense's answer for #{path.split('?').first} had no rows" unless rows.is_a?(Array)

      rows
    end

    def get(path) = answer(@http.get("#{@url}#{path}", headers: @auth), path)

    def post(path, body) = answer(@http.post("#{@url}#{path}", body: body.to_json, headers: @auth), path)

    def answer(response, path)
      endpoint = path.split("?").first
      raise Refused, "OPNsense refused the key for #{endpoint} (HTTP #{response.status}): its user needs Interfaces: Assignments" if [ 401, 403 ].include?(response.status)
      raise Refused, "OPNsense answered HTTP #{response.status} for #{endpoint}" unless response.ok?

      JSON.parse(response.body.to_s).then { _1.is_a?(Hash) ? _1 : raise(Refused, "OPNsense's answer for #{endpoint} isn't an object") }
    rescue JSON::ParserError
      raise Refused, "OPNsense's answer for #{endpoint} isn't JSON"
    end
  end
end
