# One accepted code lasts for the working session (CODE-DIALOG, FR-S.2): until when, for this session. A column of its own,
# which the release before this one neither reads nor writes: a code it accepted for 5 minutes, before or while this
# migration runs, never becomes 8 hours. That release's second_factor_passed_at is dropped once it no longer serves.
class AddSecondFactorValidUntilToOperatorSessions < ActiveRecord::Migration[8.1]
  def change
    add_column :operator_sessions, :second_factor_valid_until, :datetime
  end
end
