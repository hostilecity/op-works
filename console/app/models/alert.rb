# One alert (P1-DEPLOY, NFR-3): a condition that needs the owner, by key, such as "integration.github.failed". Raised
# while the condition holds and resolved when it clears; see Alerts for when mail goes out.
class Alert < ApplicationRecord
  scope :open, -> { where(resolved_at: nil) }

  def open? = resolved_at.nil?
end
