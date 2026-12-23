module Runs
  # What a services change's approval binds to (P4-INSTALL): the services file's exact bytes and the ansible/ tree it was
  # checked with (roles, playbook, inventory, ansible.cfg), by SHA-256, and what Ansible's check said. A change on main to
  # either after the check means a new check and a new approval (review R152-1, R152-3). It never powers a VM off.
  ServicesPlan = Data.define(:fingerprint, :summary) do
    def self.for(content, ansible_tree, summary) = new(fingerprint: Digest::SHA256.hexdigest("#{ansible_tree}\n#{content}"), summary:)

    def approved_as?(hash) = fingerprint == hash

    def power_off? = false
  end
end
