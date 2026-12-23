# The generated files a change writes again only to leave out a done rename's moved block (INSTANCE-RENAME, Generated::Moved):
# [{ "path", "content" }], beside its own files.
class AddUnmovedFilesToChangeRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :change_requests, :unmoved_files, :jsonb, default: [], null: false
    add_check_constraint :change_requests, "jsonb_typeof(unmoved_files) = 'array'", name: "change_requests_unmoved_files_is_array"
  end
end
