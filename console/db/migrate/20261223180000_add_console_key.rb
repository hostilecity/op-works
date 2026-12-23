# The fingerprint of the console's SSH key an instance is made or rebuilt with (CONSOLE-SSH-KEY): on the change from its
# plan, so an approval says it, and on the instance once it is applied. nil: made before the console recorded it.
class AddConsoleKey < ActiveRecord::Migration[8.1]
  def change
    add_column :change_requests, :console_key, :string, limit: 64
    add_column :instances, :console_key, :string, limit: 64
  end
end
