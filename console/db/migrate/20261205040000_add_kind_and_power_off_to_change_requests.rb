# What a change does (P2-RESIZE-RETIRE): requests a VM, resizes or retires one. Only a request creates a VM, so only a
# request carries a fleet-cmdb token. needs_power_off: its plan changes vCPU or memory, which the VM must be off for,
# and approving it needs a confirmation (FR-2.3).
class AddKindAndPowerOffToChangeRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :change_requests, :kind, :string, limit: 16, null: false, default: "request"
    add_column :change_requests, :needs_power_off, :boolean, null: false, default: false
    add_check_constraint :change_requests, "kind IN ('request', 'resize', 'retire')", name: "change_requests_kind"
  end
end
