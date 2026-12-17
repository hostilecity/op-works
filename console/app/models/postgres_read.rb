# The latest postgres_read run's result for one instance (SERVICE-TABS-POSTGRES, FR-4.2): one row per instance,
# replaced by each read. Its data is what Runs::PostgresReadJob checked and kept of ansible/postgres_read.yml's report:
# the server, its databases, the app databases' largest tables and hygiene, sessions held open, and the version the
# registry has for postgres:17. A session's statement has every literal replaced on the server; Redact does it again
# here, so a value can't reach a page even from a play that didn't.
#
# Maintenance names only what this listed (Names): no free text reaches SQL.
class PostgresRead < ApplicationRecord
  belongs_to :run, optional: true

  validates :tenant, :name, :read_at, presence: true

  # Read hourly (PostgresReadsJob); a read this old says so on the tab.
  STALE_AFTER = 2.hours
  IDLE_IN_TRANSACTION = /\Aidle in transaction/

  # Every literal of a statement, as $1, $2... in order: quoted strings (E'' with its backslashes), a dollar-quoted body
  # to the end of the text, and numbers that aren't part of a name or a $n. Comments go first.
  module Redact
    COMMENTS = %r{/\*.*?\*/|--[^\n]*}m
    LITERAL = /[Ee]'(?:[^'\\]|\\.|'')*(?:'|\z)|[BbXxNnUu]?&?'(?:[^']|'')*(?:'|\z)|\$[A-Za-z_0-9]*\$.*|(?<![$\w])\.?\d+(?:\.\d*)?(?:[eE][-+]?\d+)?/m

    module_function

    def call(text)
      n = 0
      text.to_s.first(4000).gsub(COMMENTS, " ").gsub(LITERAL) { "$#{n += 1}" }.first(300)
    end
  end

  def self.for(instance) = find_by(tenant: instance.tenant, name: instance.name)

  # Keeps run's checked report as the instance's read, replacing the last.
  def self.record!(run, data, read_at: Time.current)
    row = find_or_initialize_by(tenant: run.root, name: run.parameters.fetch("instance"))
    row.update!(run:, read_at:, data:)
    row
  end

  def stale?(now: Time.current) = read_at < now - STALE_AFTER

  def server = data.fetch("server", {})

  # "17.6" from "17.6 (Debian 17.6-1.pgdg13+1)".
  def version = server["version"].to_s[/\A\d+(?:\.\d+)?/]

  # The registry's newer minor version of the image's tag, or nil when it has none newer or couldn't be asked.
  def newer_version
    latest = data["latest_version"].to_s
    return nil unless latest.match?(/\A\d+\.\d+\z/) && version

    Gem::Version.new(latest) > Gem::Version.new(version) && latest.split(".").first == version.split(".").first ? latest : nil
  end

  def started_at = server["started_at"] && Time.zone.at(server["started_at"])

  def databases = data.fetch("databases", [])

  def total_bytes = databases.sum { _1["bytes"].to_i }

  def database(name) = databases.find { _1["name"] == name }

  def largest = data.fetch("largest", [])

  def dead = data.fetch("dead", [])

  def bloat = data.fetch("bloat", [])

  def unused = data.fetch("unused", [])

  def sessions = data.fetch("sessions", [])

  def errors_by_database = data.fetch("errors", {})

  def idle_sessions = sessions.select { _1["state"].to_s.match?(IDLE_IN_TRANSACTION) }

  def long_queries = sessions.select { _1["state"] == "active" }

  # How many hygiene items there are to look at.
  def findings = dead.size + bloat.size + unused.size + sessions.size + (newer_version ? 1 : 0)

  # What maintenance may name: a database the read listed, a table it listed (largest or dead), an index it listed
  # (bloated), and a session it listed idle in a transaction.
  def database?(name) = databases.any? { _1["name"] == name }

  def table?(database, schema, table) = (largest + dead).any? { _1.values_at("database", "schema", "table") == [ database, schema, table ] }

  def index?(database, schema, index) = bloat.any? { _1.values_at("database", "schema", "index") == [ database, schema, index ] }

  def index(database, schema, index) = bloat.find { _1.values_at("database", "schema", "index") == [ database, schema, index ] }

  def table(database, schema, table) = (largest + dead).find { _1.values_at("database", "schema", "table") == [ database, schema, table ] }

  def idle_session(pid) = idle_sessions.find { _1["pid"] == pid }
end
