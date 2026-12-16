# Which of the addresses a VM's guest tools report can be the VM's own (VM-GUEST-ADDRESS), as modules/vm chooses its
# record's: an IPv4 address outside 172.16.0.0/12 (Docker's default address pools: a guest running Docker reports its
# bridges, such as Kamal's kamal network, and no homelab network uses that range), link-local and loopback. Moving
# shadetree into its tenant (2026-12-16) read Kamal's 172.18.0.1 as the VM's address.
module GuestAddress
  IGNORED = [ "172.16.0.0/12", "169.254.0.0/16", "127.0.0.0/8" ].map { IPAddr.new(_1) }.freeze
  IPV4 = /\A\d{1,3}(?:\.\d{1,3}){3}\z/

  def self.own?(address)
    address = address.to_s
    return false unless address.match?(IPV4)

    ip = IPAddr.new(address)
    IGNORED.none? { _1.include?(ip) }
  rescue IPAddr::Error
    false
  end

  # The first of the addresses, in the order given, that can be the VM's own, or nil.
  def self.pick(*addresses) = addresses.flatten.find { own?(_1) }
end
