# One provider's connection (P1-INTEGRATIONS, FR-S.5): settings an operator can see, and a credential sealed to the
# worker (CredentialBox) that nobody can read back here. The worker tests it (Runs::IntegrationCheckJob) and records
# the result, so Settings shows status, last successful check and credential age.
class Integration < ApplicationRecord
  ROTATE_AFTER = 180.days
  EXPIRY_WARNING = 14.days

  belongs_to :last_check_run, class_name: "Run", optional: true

  validates :provider, inclusion: { in: ->(_) { Integrations::Catalog.keys } }, uniqueness: true

  # The integration for each provider, in catalog order, saved or not.
  def self.all_providers
    saved = where(provider: Integrations::Catalog.keys).includes(:last_check_run).index_by(&:provider)
    Integrations::Catalog.keys.map { saved[_1] || new(provider: _1) }
  end

  def self.for(key) = find_or_initialize_by(provider: Integrations::Catalog.fetch(key).key)

  def catalog = Integrations::Catalog.fetch(provider)

  def label = catalog.label

  def to_param = provider

  def audit_label = label

  def credential? = credential_box.present?

  # A missing optional field is blank: one added since the integration was saved doesn't unset it (review R100-1). A
  # renamed field saved under its former name is saved: the state bucket's prefix before TENANT-CREATE, read through
  # Integrations::Checks::StateBucket.prefixes.
  def set_up? = credential? && missing_fields.empty?

  # The required fields with no saved value: on an integration saved before a field was added (Fleet Security's public
  # dashboard address, owner 2026-12-17), what to add before it counts as set up again.
  def missing_fields = catalog.fields.reject { _1.saved?(settings) || _1.optional }

  # Saves what an operator typed: settings, and a credential if one was given (blank keeps the saved one). Refuses with
  # Integrations::Invalid carrying errors by field, and saves nothing then. Audited with the secret by name only.
  def change!(settings:, secret:, actor:, now: Time.current)
    values, errors = Integrations::Catalog.clean(catalog, settings)
    secret_value, secret_error = Integrations::Catalog.check_secret(catalog.secret, secret)
    errors[catalog.secret.name] = secret_error if secret_error
    if secret_value.nil? && !secret_error
      moved = catalog.destination_fields.select { |field| errors[field.name].nil? && values[field.name] != self.settings[field.name] }
      if !credential?
        errors[catalog.secret.name] = "can't be blank: there is no saved #{catalog.secret.label.downcase}"
      elsif moved.any? && persisted?
        # The saved credential is sent only where it was saved for (review R73-1).
        errors[catalog.secret.name] = "must be typed again: #{moved.map { _1.label.downcase }.to_sentence} changed, and the saved one is sent only where it was saved for"
      end
    end
    raise Integrations::Invalid, errors if errors.any?

    transaction do
      if provider == "vm_access"
        RequestLock.take # as a rotation of its key does when it begins
        raise Integrations::Invalid, { catalog.secret.name => "can't be changed while it is being rotated" } if ConsoleKeyRotation.current
      end
      before = self.settings
      self.settings = values
      if secret_value
        self.credential_box = CredentialBox.seal(secret_value, context: catalog.context(values))
        self.credential_set_at = now
        self.credential_expires_at = nil # the next test learns the new credential's expiry
      end
      diff = values.keys.union(before.keys).filter_map { |key| [ key, [ before[key], values[key] ] ] unless before[key] == values[key] }.to_h
      next false if diff.empty? && secret_value.nil?

      save!
      Audit.record(actor:, action: Audit::Actions::INTEGRATION_CHANGED, target: self, target_label: label, changes: diff,
                   secrets: secret_value ? [ catalog.secret.name ] : [])
      true
    end
  end

  # Worker only (CredentialBox raises NoKey elsewhere). Opens only for the destination in the settings now: a box saved
  # for another address raises Unreadable.
  def credential = CredentialBox.open(credential_box, context: catalog.context(settings))

  # Called by the worker when a test ends. results: [{ "ok" => bool, "text" => masked text }]. Kept only if this run is
  # still the integration's latest test, so a test that began before a newer save can't speak for it (review R73-3).
  # Returns whether it was kept.
  def record_check!(run:, results:, expires_at: nil, now: Time.current)
    passed = self.class.passed?(results)
    changes = { last_checked_at: now, last_check_state: passed ? "passed" : "failed", check_results: results, updated_at: now }
    changes[:last_success_at] = now if passed
    changes[:credential_expires_at] = expires_at if expires_at
    kept = self.class.where(id:, last_check_run_id: run.id).update_all(changes).positive?
    reload if kept
    kept
  end

  # Every check ran and passed; no checks is not a pass. An optional check (Cloudflare Tunnel's permission on the
  # Cloudflare token, CLOUDFLARE-TUNNEL-SERVICE) that failed doesn't fail the test: it gates only its own feature.
  def self.passed?(results) = results.any? && results.all? { _1["ok"] || _1["optional"] == true }

  # What Settings shows: :not_set_up, :checking, :failed, :expiring, :passed or :untested. A pass is news only from the
  # latest test: when that one ended without a result, as one the worker stopped does, what is saved now may not be what
  # passed.
  def status(now: Time.current)
    result = last_result(now:)
    result.in?(%i[passed expiring]) && test_unfinished? ? :untested : result
  end

  # Whether the latest test ended without a result.
  def test_unfinished? = last_check_run&.finished? && (last_checked_at.nil? || last_checked_at < last_check_run.created_at)

  # The same by the last test that gave a result, whatever came after it: what a feature that needs the credential and the
  # alerts go by, so a test that was stopped neither takes it away nor clears an alert.
  def last_result(now: Time.current)
    return :not_set_up unless set_up?
    return :checking if last_check_run && !last_check_run.finished?
    return :untested if last_check_state.nil? || (credential_set_at && last_checked_at && last_checked_at < credential_set_at)
    return :failed if last_check_state == "failed"
    return :expiring if credential_expires_at && credential_expires_at < now + EXPIRY_WARNING

    :passed
  end

  # Runs that can't succeed without the connection. A plan reaches vSphere and Cloudflare only for a root that has instances.
  # Fleet Security isn't among them: a run goes on without it, so what it read last says so (Instance#fleet_read_at).
  ON_THE_INSTANCE = %w[size_check service_check backup_check postgres_read docker_read ssh_keys_read].freeze
  WORK = {
    "vsphere" => ->(runs) { runs.where(job_type: "plan", root: Instance.current.where(in_state: true).select(:tenant)) },
    "vsphere_network" => ->(runs) { runs.where(job_type: "plan", root: Tenants::Roots::HOST) },
    "github_app" => ->(runs) { runs.where(job_type: "plan") },
    "cloudflare" => ->(runs) { runs.where(job_type: "plan", root: Instance.current.where(in_state: true).where.not(dns_name: nil).select(:tenant)) },
    "state_bucket" => ->(runs) { runs.where(job_type: "plan") },
    "opnsense" => ->(runs) { runs.where(job_type: "alias_sync").or(runs.where(job_type: "plan", root: Tenants::Roots::NETWORK)) },
    "vm_access" => ->(runs) { runs.where(job_type: ON_THE_INSTANCE) },
    "backup_bucket" => ->(runs) { runs.where(job_type: "backup_check") }
  }.freeze

  # Whether what its last test failed on is over: it got no answer then, and has done its work since. Nothing tests one on a
  # schedule. A permission that the test found missing, or too much, stays until the next test: work that needs less says
  # nothing about it. So does a test from before its results said which it was.
  def worked_since_test?
    failures = check_results.reject { _1["ok"] || _1["optional"] }
    return false unless last_checked_at && failures.any? && failures.all? { _1["unreachable"] }
    return Instance.current.exists?(fleet_read_at: last_checked_at..) if provider == "fleet_cmdb"

    WORK.fetch(provider).call(Run.where(state: "succeeded", created_at: last_checked_at..)).exists?
  end

  def rotate?(now: Time.current) = credential_set_at.present? && credential_set_at < now - ROTATE_AFTER
end
