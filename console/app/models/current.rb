# Per-request context: the signed-in operator and their session (P1-ACCESS). P1-AUDIT records them as the actor.
class Current < ActiveSupport::CurrentAttributes
  attribute :operator, :operator_session
end
