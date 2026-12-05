# A requested VM's one-time fleet-cmdb token (P2-REQUEST, FR-2.2, ADR 0008): sealed to the worker, which alone opens it,
# kept only until the change is applied or rejected.
class AddFleetTokenToChangeRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :change_requests, :token_box, :binary
    add_column :change_requests, :token_saved_at, :datetime
    add_check_constraint :change_requests, "(token_box IS NULL) OR (token_saved_at IS NOT NULL)", name: "change_requests_token_has_time"
  end
end
