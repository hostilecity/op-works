# Instance access (SSH), saved with a real key as its last test left it: passed, unless told, with its public key shown.
module VmAccessSupport
  # The owner's key, as main lists it.
  OWNER = "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "o" * 32 ].pack("Na*Na*") ].pack("m0")} owner".freeze

  # One pair for the whole run, and another to replace it with: [private, "type body"].
  def self.pair(name)
    @pairs ||= {}
    @pairs[name] ||= Dir.mktmpdir do |dir|
      path = File.join(dir, "key")
      system("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "test", "-f", path, exception: true)
      [ File.read(path), File.read("#{path}.pub").split.first(2).join(" ") ]
    end
  end

  # The keys on every instance, as the console writes them to main: nothing is planned without the file.
  def personal_keys_file(*lines) = Generated::PersonalKeysFile.new(lines: lines.presence || [ OWNER ]).content

  def public_key(name = :first) = VmAccessSupport.pair(name).last

  def console_key(name = :first) = Integrations::InstanceAccess.fingerprint(public_key(name))

  def vm_access!(name = :first, user: "engineer", state: "passed")
    Integration.transaction { Integration.for("vm_access").change!(settings: { user: }, secret: VmAccessSupport.pair(name).first, actor: Audit::SYSTEM) }
    Integration.for("vm_access").tap do |integration|
      integration.update_columns(last_check_state: state, last_checked_at: integration.credential_set_at, check_results: [ { "ok" => state == "passed", "text" => "Its public key, #{console_key(name)}: #{public_key(name)} homelab-console-worker" } ])
    end
  end
end

RSpec.configure { |config| config.include VmAccessSupport }
