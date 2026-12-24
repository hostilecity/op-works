# An alias the owner made in OPNsense, as the worker last read it (ACCESS-EGRESS, FR-6.5). Read-only here: the console
# never creates, edits or deletes one. Its own opw_ aliases and OPNsense's built-in ones aren't recorded.
class OpnsenseAlias < ApplicationRecord
  # OPNsense's own: interface nets, and the lists it keeps itself.
  BUILT_IN = %w[bogons bogonsv6 virusprot sshlockout].freeze
  SYNC_EVERY = 1.day

  scope :present, -> { where(missing_since: nil) }

  validates :name, format: { with: Generated::AccessFile::ALIAS }, uniqueness: true

  def missing? = missing_since.present?

  # Its type in words, as OPNsense's alias list names it (ACCESS-V3).
  TYPE_LABELS = { "host" => "Host", "network" => "Network", "port" => "Port", "url" => "URL", "urltable" => "URL table", "urljson" => "URL table (JSON)",
                  "geoip" => "GeoIP", "networkgroup" => "Network group", "mac" => "MAC", "asn" => "ASN", "dynipv6host" => "Dynamic IPv6 host", "authgroup" => "OpenVPN group" }.freeze

  def type_label = TYPE_LABELS.fetch(alias_type, alias_type.humanize)

  # Characters that show nothing: every kind of space, and those a font leaves out or draws as one.
  BLANK = /[\p{Z}\p{C}\p{Default_Ignorable_Code_Point}\u2800]/

  # Its description as an outbound rule's note: what a note keeps, with no character that can't be seen, since it goes into
  # the tenant's file unread; nil where nothing would show. Cut as Edit note's maxlength counts, in UTF-16 units.
  def note
    text = Generated::TenantAccessFile.note(description.to_s.gsub(/\p{Cf}/, ""))
    text = text.chop while text.encode("UTF-16LE").bytesize > Generated::AccessFile::REASON * 2
    text.strip unless text.gsub(BLANK, "").empty?
  end

  def self.last_synced_at = maximum(:seen_at)

  # The last read of them when it failed, or nil. The aliases here are from before it then.
  def self.failed_sync = Run.where(job_type: "alias_sync", state: %w[succeeded failed]).order(:id).last&.then { _1 if _1.failed? }

  # Why a read of them failed, in a few words: what AliasSyncJob said, which holds no secret and nothing of OPNsense's answer
  # but its status, or, when it said nothing, as for one a stopped worker left, the run's own reason.
  def self.why_failed(run) = run.failure_said&.sub(/ \(SHA-256 [^)]*\)/, "")&.delete_suffix(".")&.truncate(120) || run.failure_text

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
