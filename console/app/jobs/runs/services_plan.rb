module Runs
  # What a services change's approval binds to (P4-INSTALL): the services file's exact bytes, by SHA-256, and what
  # Ansible's check said about it. A services change never powers a VM off.
  ServicesPlan = Data.define(:fingerprint, :summary) do
    def self.for(content, summary) = new(fingerprint: Digest::SHA256.hexdigest(content.to_s), summary:)

    def power_off? = false
  end
end
