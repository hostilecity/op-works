# Request instance's four steps (REQUEST-STEPS): what a request has been given so far, kept between its pages. Its id is
# random and made before the row is (a GET writes nothing), so the page before the first save has its address already.
# The table is new, so the release before this one doesn't miss or mind it.
class CreateInstanceDrafts < ActiveRecord::Migration[8.1]
  def change
    create_table :instance_drafts, id: :uuid, default: nil do |t|
      t.references :operator, null: false, foreign_key: { on_delete: :cascade }
      t.references :change_request, foreign_key: { on_delete: :cascade }
      t.jsonb :form, null: false, default: {}
      t.integer :reached, null: false, default: 0
      t.string :tried, array: true, null: false, default: []
      t.integer :revision, null: false, default: 0
      t.integer :next_row, null: false, default: 1
      t.timestamps
      t.index :updated_at
      t.check_constraint "jsonb_typeof(form) = 'object'", name: "instance_drafts_form_is_object"
    end
  end
end
