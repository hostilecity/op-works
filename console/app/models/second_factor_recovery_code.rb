# One of an operator's recovery codes: an HMAC of the code, never the code, and when it was used. Each
# works once, wherever a 6-digit code is asked for.
class SecondFactorRecoveryCode < ApplicationRecord
  belongs_to :second_factor

  scope :unused, -> { where(used_at: nil) }
end
