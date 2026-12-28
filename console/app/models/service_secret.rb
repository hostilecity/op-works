# A value a service's secret input names (P4-INSTALL, FR-4.3, AC-4.3; ADR 0008): sealed to the worker (CredentialBox) as
# soon as it is typed, so this app can save it but never read it back, and set by the worker as the environment variable
# of that name for the Ansible runs that need it. Never in git, the run log (masked) or a page after saving.
class ServiceSecret < ApplicationRecord
  NAME = ServiceCatalog::ENV_NAME
  MIN_LENGTH = 8 # the log masks only values of RunLog::Masker::MIN_LENGTH (6) or more
  MAX_BYTES = 4096

  validates :name, format: { with: NAME, message: "must be an environment variable name: capitals, digits and underscores" }, uniqueness: true
  validates :name, format: { without: Runs::AnsibleWork::RESERVED_ENV, message: "is one Ansible, ssh, git or Python reads: pick another" }

  def self.context(name) = "service_secret:#{name}"

  def to_param = name

  def audit_label = "Service secret #{name}"

  # Sets or replaces the value, audited by name only. Raises ActiveRecord::RecordInvalid for a bad name or value.
  def self.put!(name:, value:, actor:, now: Time.current)
    secret = find_or_initialize_by(name: name.to_s.strip)
    unless value.is_a?(String) && value.length >= MIN_LENGTH && value.bytesize <= MAX_BYTES && !value.match?(/[\r\n]/)
      secret.errors.add(:value, "must be one line of text, #{MIN_LENGTH} characters to #{MAX_BYTES} bytes")
      raise ActiveRecord::RecordInvalid, secret
    end

    transaction do
      replacing = secret.persisted?
      secret.update!(box: CredentialBox.seal(value, context: context(secret.name)), set_by_label: actor.email, set_at: now)
      Audit.record(actor:, action: Audit::Actions::SERVICE_SECRET_SET, target: secret, changes: { "name" => secret.name, "replaced" => replacing })
      secret
    end
  end

  # Saves one the console made (MadePassword), audited by name only: whether it could, false when the name is taken, also by
  # one saved at the same moment, which is never replaced.
  def self.add(name:, value:, actor:, now: Time.current)
    row = insert({ name:, box: CredentialBox.seal(value, context: context(name)), set_by_label: actor.email, set_at: now }, unique_by: :name, returning: :id)
    return false if row.empty?

    Audit.record(actor:, action: Audit::Actions::SERVICE_SECRET_SET, target: find(row.first["id"]), changes: { "name" => name, "replaced" => false, "made" => true })
    true
  end

  def remove!(actor:)
    transaction do
      destroy!
      Audit.record(actor:, action: Audit::Actions::SERVICE_SECRET_REMOVED, target: self, changes: { "name" => name })
    end
  end

  # On the worker only.
  def value = CredentialBox.open(box, context: self.class.context(name))
end
