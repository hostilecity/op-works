# P1-DEPLOY. deploy_pauses: at most one row, the pause a deploy sets so no run starts while two workers overlap.
# alerts: one row per alert kind and subject, so an alert is emailed once and again only after a while (NFR-3).
# heartbeats: the worker's scheduler writes one each minute, which /health reads.
class CreateDeployPausesAndAlerts < ActiveRecord::Migration[8.1]
  def change
    create_table :deploy_pauses do |t|
      t.datetime :paused_at, null: false
      t.string :revision, limit: 64 # the release being deployed, as the deploy hook gives it
    end
    add_check_constraint :deploy_pauses, "id = 1", name: "deploy_pauses_single_row"

    create_table :heartbeats, id: false do |t|
      t.string :name, null: false, limit: 32, primary_key: true
      t.datetime :beat_at, null: false
    end

    create_table :alerts do |t|
      t.string :key, null: false, limit: 128, index: { unique: true }
      t.string :subject, null: false, limit: 255
      t.datetime :first_raised_at, null: false
      t.datetime :last_sent_at
      t.datetime :resolved_at
      t.timestamps
    end
  end
end
