# A change the console makes through a pull request (P2-APPROVE-APPLY, FR-S.2, ADR 0001): the generated files it
# writes, the pull request, the plan of its head, the approval, the merge and the apply.
class CreateChangeRequests < ActiveRecord::Migration[8.1]
  def change
    create_table :change_requests do |t|
      t.string :project, limit: 64, null: false
      t.string :title, limit: 120, null: false
      t.jsonb :files, null: false, default: []
      t.string :state, limit: 32, null: false, default: "proposing"
      t.string :requested_by_type, limit: 16, null: false
      t.bigint :requested_by_id
      t.string :requested_by_label, limit: 254, null: false
      t.string :branch, limit: 120
      t.integer :pr_number
      t.string :base_sha, limit: 40
      t.string :head_sha, limit: 40
      t.references :plan_run, foreign_key: { to_table: :runs }
      t.string :plan_hash, limit: 64
      t.string :approved_plan_hash, limit: 64
      t.string :approved_head_sha, limit: 40
      t.string :approved_base_sha, limit: 40
      t.string :approved_by_label, limit: 254
      t.datetime :approved_at
      t.string :merge_sha, limit: 40
      t.references :apply_run, foreign_key: { to_table: :runs }
      t.string :ended_by_label, limit: 254
      t.text :failure
      t.timestamps
      t.index :state
      t.check_constraint "state IN ('proposing', 'waiting_for_approval', 'applying', 'applied', 'rejected', 'failed')", name: "change_requests_state"
      t.check_constraint "jsonb_typeof(files) = 'array'", name: "change_requests_files_is_array"
      t.check_constraint "state <> 'applying' OR approved_plan_hash IS NOT NULL", name: "change_requests_applying_is_approved"
    end
  end
end
