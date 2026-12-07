# The service catalog as main had it at the latest plan (P4-INSTALL, ADR 0009): the web app has no checkout of the
# repository, so the worker records each role's meta/console.yml here (Runs::ServicesSync). One row, replaced each time.
# Each entry is kept as YAML text: jsonb reorders a mapping's keys, and an entry's input order decides the bytes of the
# services files the console writes.
class StoredCatalog < ApplicationRecord
  self.table_name = "service_catalogs"

  validates :commit_sha, format: { with: /\A[0-9a-f]{40}\z/ }

  def self.latest = order(synced_at: :desc, id: :desc).first

  # The catalog, or nil before the first plan has recorded one. Invalid if what was recorded no longer checks.
  def self.catalog = latest&.catalog

  def catalog
    # A row recorded before entries were YAML text holds mappings: read as they are until the next plan rewrites it.
    ServiceCatalog.from_data(entries.transform_values { _1.is_a?(Hash) ? _1 : YAML.safe_load(_1.to_s) })
  rescue Psych::Exception => e
    raise ServiceCatalog::Invalid, "the recorded catalog isn't YAML: #{e.message}"
  end

  def self.record!(catalog:, commit_sha:, now: Time.current)
    transaction do
      connection.execute(sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "stored_catalog" ])) # one row, whichever plan records first
      row = latest || new
      row.update!(entries: catalog.data.transform_values(&:to_yaml), commit_sha:, synced_at: now)
      where.not(id: row.id).delete_all
      row
    end
  end
end
