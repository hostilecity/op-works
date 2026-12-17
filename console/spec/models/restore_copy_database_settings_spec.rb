require "rails_helper"

# Replace's settings copy (SERVICE-TABS-POSTGRES, ansible/sql/restore_copy_database_settings.sql), run against the
# suite's own server as the play runs it: psql's variables and \gexec done here, each generated statement run in turn.
# The copy gets the original's owner, connection limit, grants (a grant option too) and settings, a list setting with a
# quoted, comma-holding element and a role's setting in the database among them, and a value never runs as SQL.
RSpec.describe "Replace's database settings copy" do
  let(:sql) { Rails.root.join("../ansible/sql/restore_copy_database_settings.sql").read }
  let(:suffix) { SecureRandom.hex(4) }
  let(:db) { "spec_original_#{suffix}" }
  let(:into) { "spec_copy_#{suffix}" }
  let(:app) { "spec_app_#{suffix}" }
  let(:reader) { "spec_reader_#{suffix}" }
  # Outside the example's transaction: CREATE DATABASE can't run in one.
  let(:conn) { PG.connect(**ActiveRecord::Base.connection.raw_connection.conninfo_hash.compact.except(:fallback_application_name).merge(dbname: "postgres")) }

  # What psql does with the file: :'name' as a literal, and each \gexec runs every value its query returns.
  def run_copy
    text = sql.gsub(":'db'", conn.escape_literal(db)).gsub(":'into'", conn.escape_literal(into))
    text.split("\\gexec").each do |chunk|
      query = chunk.lines.reject { _1.lstrip.start_with?("--") }.join
      next if query.strip.empty?

      conn.exec(query).values.flatten.compact.each { conn.exec(_1) }
    end
  end

  def settings(name) = conn.exec_params("SELECT s.setrole <> 0 AS role, s.setconfig FROM pg_db_role_setting s JOIN pg_database d ON d.oid = s.setdatabase WHERE d.datname = $1 ORDER BY 1", [ name ]).values

  def facts(name) = conn.exec_params("SELECT pg_get_userbyid(datdba), datconnlimit, datacl::text FROM pg_database WHERE datname = $1", [ name ]).values.first

  after do
    [ db, into ].each { conn.exec("DROP DATABASE IF EXISTS #{conn.quote_ident(_1)}") }
    [ reader, app ].each { conn.exec("DROP ROLE IF EXISTS #{conn.quote_ident(_1)}") }
    conn.close
  end

  it "gives the copy the original's owner, connection limit, grants and settings exactly" do
    conn.exec("CREATE ROLE #{app}")
    conn.exec("CREATE ROLE #{reader}")
    conn.exec("CREATE DATABASE #{db} OWNER #{app}")
    conn.exec("CREATE DATABASE #{into}")
    conn.exec("ALTER DATABASE #{db} CONNECTION LIMIT 40")
    conn.exec("REVOKE ALL ON DATABASE #{db} FROM PUBLIC")
    conn.exec("GRANT CONNECT ON DATABASE #{db} TO #{reader} WITH GRANT OPTION")
    conn.exec(%(ALTER DATABASE #{db} SET search_path = "$user", public, "a,b"))
    conn.exec("ALTER DATABASE #{db} SET application_name = $$x'; DROP DATABASE #{into}; --$$")
    conn.exec("ALTER ROLE #{reader} IN DATABASE #{db} SET work_mem = '8MB'")

    run_copy
    original, copy = facts(db), facts(into)
    expect(copy[0..1]).to eq([ app, "40" ])
    expect(copy[2]).to eq(original[2])
    expect(copy[2]).to include("#{reader}=c*/")
    expect(settings(into)).to eq(settings(db))
    expect(settings(into).first.last).to include(%(search_path=\\"$user\\", public, \\"a,b\\"))
  end
end
