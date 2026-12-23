require "open3"

module Integrations
  module Checks
    # The worker's SSH key for the VMs (P4-INSTALL, ADR 0009): Ansible signs in with it as the admin user cloud-init
    # creates. The check proves the key is an unencrypted OpenSSH key of a strong type and shows its public key. The
    # worker puts it on each instance it makes or rebuilds (Runs::ConsoleKey); one that existed before needs it in its
    # authorized_keys by hand. It signs in nowhere: an Ansible check run does that, against one instance.
    class VmAccess < Check
      TYPES = { "ssh-ed25519" => "Ed25519", "ecdsa-sha2-nistp256" => "ECDSA P-256", "ecdsa-sha2-nistp384" => "ECDSA P-384",
                "ecdsa-sha2-nistp521" => "ECDSA P-521", "ssh-rsa" => "RSA" }.freeze
      MIN_RSA_BITS = 3072

      # Each line of the key is masked on its own, as the log may show any of them.
      def self.secrets(credential, name)
        lines = credential.to_s.lines.map(&:strip).reject { _1.start_with?("-----") }.select { _1.length >= RunLog::Masker::MIN_LENGTH }
        { name => lines.join("\n") }
      end

      # The public key of an OpenSSH private key, or nil when ssh-keygen can't read it without a passphrase.
      def self.public_key(private_key)
        Dir.mktmpdir("vm-access") do |dir|
          path = File.join(dir, "key")
          File.write(path, private_key.to_s.end_with?("\n") ? private_key : "#{private_key}\n", perm: 0o600)
          out, status = Open3.capture2e("ssh-keygen", "-y", "-P", "", "-f", path)
          status.success? ? out.strip : nil
        end
      end

      private

      def checks
        public_key = self.class.public_key(@credential)
        stop("ssh-keygen can't read the key without a passphrase: save an unencrypted OpenSSH private key") unless public_key

        type, body = public_key.split(" ", 3)
        stop("#{type} keys aren't accepted: use Ed25519") unless TYPES.key?(type)
        if type == "ssh-rsa" && (bits = rsa_bits(body)) < MIN_RSA_BITS
          stop("A #{bits}-bit RSA key is too weak: use Ed25519, or RSA of #{MIN_RSA_BITS} bits or more")
        end
        passed("An unencrypted #{TYPES.fetch(type)} key, for the user #{@settings['user']}")
        passed("Its public key, #{Integrations::InstanceAccess.fingerprint(public_key)}: #{type} #{body} homelab-console-worker")
      end

      # The RSA modulus's bits, from the public key's wire format: string type, mpint e, mpint n.
      def rsa_bits(body)
        blob = Base64.strict_decode64(body)
        fields = []
        offset = 0
        3.times do
          length = blob.byteslice(offset, 4).unpack1("N")
          fields << blob.byteslice(offset + 4, length)
          offset += 4 + length
        end
        fields[2].bytes.drop_while(&:zero?).then { |bytes| bytes.empty? ? 0 : ((bytes.size - 1) * 8) + bytes.first.bit_length }
      end
    end
  end
end
