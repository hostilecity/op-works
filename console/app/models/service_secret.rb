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

  # Which instances' services name each secret, on main or in a change that isn't done or can be tried again: { name => ["db-1"] },
  # with the change's number for one that main doesn't have.
  def self.users
    named = InstanceService.where.not(services: {}).each_with_object(Hash.new { |hash, key| hash[key] = {} }) { |row, found| row.secret_names.each { found[_1][row.name] = row.name } }
    unfinished = ChangeRequest.where(state: [ *ChangeRequest::OPEN, "failed" ]).order(:id).select { |change| !change.failed? || change.merged? || change.plan_again? }
    unfinished.each do |change|
      change.files.filter_map { _1["services"] if _1.is_a?(Hash) }.each do |file|
        next unless file["services"].is_a?(Hash) # Check and approve's has none, and a rename's are main's

        InstanceService.new(services: file["services"]).secret_names.each { |name| named[name][file["name"]] ||= "#{file['name']} (change ##{change.id})" }
      end
    end
    named.transform_values(&:values)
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
