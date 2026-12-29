# A public key that may sign in to instances (SSH-KEYS; docs/backlog/specs/ssh-keys.md). Never a private one.
#
# personal: one main lists in admin_ssh_public_keys but the console's own, as the worker last read it (Runs::SshKeysSync),
# by its comment. On every new and rebuilt instance.
#
# deploy: what was a tenant's one deploy key, before a key was one instance's (InstanceKey). None is made any more. The rows stay for a
# rollback, and for the instances that have such a key (InstanceKey.carry_over!) or were promised it by a change that waited.
class SshKey < ApplicationRecord
  # Said to whoever pasted or made it. Never has what was typed.
  class Refused < StandardError; end

  PRIVATE = /PRIVATE KEY/
  NOT_A_KEY = "That isn't a public key. Paste the whole line, such as ssh-ed25519 AAAA…".freeze
  ITS_PRIVATE_HALF = "That's a private key. It wasn't kept. Paste the one that ends in .pub".freeze

  validates :kind, inclusion: { in: %w[personal deploy] }
  validates :fingerprint, format: { with: %r{\ASHA256:[A-Za-z0-9+/]{43}\z} }
  validates :public_key, format: { with: %r{\A[a-z0-9-]+ [A-Za-z0-9+/]+=*\z} }

  scope :personal, -> { where(kind: "personal").order(:name, :id) }

  class << self
    # "type body" of what was typed, or Refused. Its comment goes, and a line with options isn't taken.
    def read(typed)
      text = typed.to_s.strip
      raise Refused, ITS_PRIVATE_HALF if text.match?(PRIVATE)

      type, body = text.split(/[ \t]+/, 3)
      raise Refused, NOT_A_KEY unless text.lines.one? && type.match?(/\A(?:ssh|ecdsa|sk-ssh|sk-ecdsa)-[a-z0-9@.-]{1,60}\z/)
      raise Refused, NOT_A_KEY if Integrations::Checks::VmAccess::TYPES.key?(type) && Integrations::Checks::VmAccess.fields_of(type, body).nil?

      refusal = Integrations::Checks::VmAccess.refusal("#{type} #{body}")
      raise Refused, refusal.upcase_first if refusal
      raise Refused, "That key is too long: use Ed25519" if body.length > 2_000

      "#{type} #{body}"
    end
  end
end
