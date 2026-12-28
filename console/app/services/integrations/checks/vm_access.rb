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
          out, _warnings, status = Open3.capture3("ssh-keygen", "-y", "-P", "", "-f", path)
          status.success? ? out.strip : nil
        end
      end

      # Why a public key ("type body ...") isn't taken, or nil: its type, a body that isn't that type's key, or its size.
      def self.refusal(public_key)
        type, body = public_key.to_s.split(" ", 3)
        return "#{type} keys aren't accepted: use Ed25519" unless TYPES.key?(type)

        fields = wire_fields(body)
        return "ssh-keygen gave no #{TYPES.fetch(type)} public key: save the key again" unless fields&.first == type
        return unless type == "ssh-rsa" && (bits = bits(fields.fetch(2, ""))) < MIN_RSA_BITS

        "A #{bits}-bit RSA key is too weak: use Ed25519, or RSA of #{MIN_RSA_BITS} bits or more"
      end

      # The strings and numbers of a body that is a key of that type, or nil.
      def self.fields_of(type, body) = wire_fields(body)&.then { _1 if _1.first == type && _1.size > 1 && (type != "ssh-ed25519" || _1.map(&:bytesize) == [ 11, 32 ]) }

      # The strings and numbers of a public key's wire format, each after its length; nil when it isn't one.
      def self.wire_fields(body)
        rest = Base64.strict_decode64(body.to_s)
        fields = []
        until rest.empty?
          length = rest.unpack1("N")
          return nil if length.nil? || rest.bytesize < 4 + length

          fields << rest.byteslice(4, length)
          rest = rest.byteslice((4 + length)..)
        end
        fields
      rescue ArgumentError
        nil
      end

      def self.bits(number) = number.bytes.drop_while(&:zero?).then { |bytes| bytes.empty? ? 0 : ((bytes.size - 1) * 8) + bytes.first.bit_length }
      private_class_method :wire_fields, :bits

      private

      def checks
        public_key = self.class.public_key(@credential)
        stop("ssh-keygen can't read the key without a passphrase: save an unencrypted OpenSSH private key") unless public_key

        refusal = self.class.refusal(public_key)
        stop(refusal) if refusal

        type, body = public_key.split(" ", 3)
        passed("An unencrypted #{TYPES.fetch(type)} key, for the user #{@settings['user']}")
        passed("Its public key, #{Integrations::InstanceAccess.fingerprint(public_key)}: #{type} #{body} homelab-console-worker")
      end
    end
  end
end
