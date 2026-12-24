module Runs
  # Which SSH host key an instance's name may answer with, the same for every way the worker signs in: Ansible
  # (AnsibleWork#pin_renamed!), a reboot's looks (RebootJob) and one command (InstanceShell).
  #
  # A DNS rename moves the instance's pinned key to its new name, after its merge. Until it has, nothing connects: under the
  # new name nothing is pinned, so any key would be taken, and given what the run carries. From then on, until a rebuild
  # gives the instance new keys, only the pinned one is taken. Any other name's key is trusted on first use.
  #
  # unfinished: the rename that isn't done, or nil.
  HostKeyRule = Data.define(:pinned, :unfinished) do
    def self.for(tenant, name, host)
      rename = ChangeRequest.latest_dns_rename(tenant, name, host)
      new(pinned: rename&.host_key_settled? || false, unfinished: (rename unless rename.nil? || rename.host_key_settled?))
    end

    # ssh's StrictHostKeyChecking.
    def self.checking(pinned) = pinned ? "yes" : "accept-new"
  end
end
