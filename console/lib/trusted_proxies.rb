require "ipaddr"

# The addresses allowed to say who the visitor is (R62-1), from TRUSTED_PROXIES: comma-separated addresses or CIDRs.
#
# Requests reach the console through two hops: cloudflared on the lb VM, then kamal-proxy on the console VM. kamal-proxy
# connects from the kamal Docker network and appends lb's address to X-Forwarded-For, so both must be listed: the kamal
# network's subnet and lb's LAN address. With only the subnet, every visitor would appear to be lb; with all private
# ranges (Rails' default), any LAN host that reaches kamal-proxy directly could name any address.
module TrustedProxies
  module_function

  # The list for config.action_dispatch.trusted_proxies, or nil to keep Rails' default when nothing is set. Raises on an
  # entry that is not an address, so a typo stops the boot instead of trusting the wrong hop.
  def parse(value)
    entries = value.to_s.split(",").map(&:strip).reject(&:empty?)
    return nil if entries.empty?

    entries.map do |entry|
      IPAddr.new(entry)
    rescue IPAddr::Error
      raise ArgumentError, "TRUSTED_PROXIES: #{entry.inspect} is not an IP address or CIDR"
    end
  end
end
