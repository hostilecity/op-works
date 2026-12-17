# Small record builders for specs, and time helpers.
module RecordHelpers
  # An operator as a first sign-in leaves one, without the pages. Only :operator is known.
  def create(kind, **attributes)
    raise ArgumentError, "no builder for #{kind}" unless kind == :operator

    @operator_sequence = (@operator_sequence || 0) + 1
    Operator.create!(email: "operator#{@operator_sequence}@example.com", google_uid: (2_000_000_000_000 + @operator_sequence).to_s,
                     name: "Example Operator", **attributes)
  end
end

# The Cloudflare integration with a passing check that reached these zones (VM-DNS-ZONE): what Request VM offers.
module CloudflareZones
  # account: the zones' account the check recorded (CLOUDFLARE-TUNNEL-SERVICE), or none.
  def cloudflare_checked!(*zones, ids: zones.to_h { [ _1, Digest::MD5.hexdigest(_1) ] }, state: "passed", account: nil)
    integration = Integration.for("cloudflare")
    Integration.transaction { integration.change!(settings: { zones: zones.join(", ") }, secret: "cf-token-#{'c' * 30}", actor: Audit::SYSTEM) }
    results = zones.map { { "ok" => true, "text" => "Reads DNS in #{_1}", "zone" => { "name" => _1, "id" => ids.fetch(_1) } } }
    results << { "ok" => true, "text" => "Lists Cloudflare Tunnels in the zones' account", "account" => { "id" => account } } if account
    integration.update_columns(last_check_state: state, last_checked_at: integration.credential_set_at + 1.second, check_results: results)
    integration
  end
end

RSpec.configure do |config|
  config.include RecordHelpers
  config.include CloudflareZones
  config.include ActiveSupport::Testing::TimeHelpers
end

# Removes audit events in specs: those committed by specs that run outside the test transaction, or, inside it, those
# an example's setup recorded. The append-only trigger is off for this connection only while it runs (session_replication_role needs a superuser, as CI's
# and a local cluster's default role are). Never used by the app.
module AuditCleanup
  def delete_committed_audit_events(**where)
    connection = ActiveRecord::Base.connection
    connection.execute("SET session_replication_role = replica")
    (where.empty? ? AuditEvent.all : AuditEvent.where(**where)).delete_all
  ensure
    connection.execute("SET session_replication_role = origin")
  end
end

RSpec.configure { |config| config.include AuditCleanup }
