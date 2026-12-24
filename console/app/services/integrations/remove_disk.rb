module Integrations
  # Whether the console may take a volume's disk off its instance (VirtualMachine.Config.RemoveDisk), as the ESXi host's
  # last passing Test found it (Checks::Vsphere#remove_disk), and which way of asking worked there. Detach asks that way
  # alone, again before it touches anything; with none, ESXi's answer to the request itself is the last word.
  module RemoveDisk
    class << self
      # "yes", "no" or "unknown"; nil without a passing Test of the credential saved now.
      def held(integration = Integration.for("vsphere")) = facts(integration)["held"]

      # One of Checks::Vsphere::WAYS, or nil when no way could tell.
      def way(integration = Integration.for("vsphere")) = (facts(integration)["way"] if %w[yes no].include?(held(integration)))

      private

      def facts(integration)
        return {} unless integration.set_up? && %i[passed expiring].include?(integration.last_result)

        integration.check_results.filter_map { _1["remove_disk"] }.first.to_h
      end
    end
  end
end
