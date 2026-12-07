# An alias the owner made in OPNsense, as the worker last read it (ACCESS-EGRESS, FR-6.5). Read-only here: the console
# never creates, edits or deletes one. Its own opw_ aliases and OPNsense's built-in ones aren't recorded.
class OpnsenseAlias < ApplicationRecord
  # OPNsense's own: interface nets, and the lists it keeps itself.
  BUILT_IN = %w[bogons bogonsv6 virusprot sshlockout].freeze
  SYNC_EVERY = 1.day

  scope :present, -> { where(missing_since: nil) }

  validates :name, format: { with: Generated::AccessFile::ALIAS }, uniqueness: true

  def missing? = missing_since.present?

  def self.last_synced_at = maximum(:seen_at)

  # Whether OPNsense lists it as one of the owner's.
  def self.owners?(row) = row["name"].is_a?(String) && !row["name"].start_with?("opw_", "__") && !BUILT_IN.include?(row["name"]) && row["type"] != "internal"

  # Records what a sync read: each of the owner's aliases seen now, and missing_since on those it no longer lists.
  def self.record!(rows, now: Time.current)
    rows = rows.select { owners?(_1) && Generated::AccessFile::ALIAS.match?(_1["name"]) }
    transaction do
      rows.each do |row|
        record = find_or_initialize_by(name: row["name"])
        record.update!(alias_type: row["type"].to_s.first(32), description: row["description"].to_s.first(255).presence,
                       entries: row["content"].to_s.split(/[\n,]/).reject(&:blank?).size, seen_at: now, missing_since: nil)
      end
      where(missing_since: nil).where.not(name: rows.map { _1["name"] }).update_all(missing_since: now, updated_at: now)
    end
    rows.size
  end
end
