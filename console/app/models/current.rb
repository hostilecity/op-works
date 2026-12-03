# Per-request context: the signed-in operator and their session (P1-ACCESS). Audit.record takes the request id from here.
class Current < ActiveSupport::CurrentAttributes
  attribute :operator, :operator_session, :request_id
end
