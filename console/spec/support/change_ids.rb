# A change whose files name its own id (a rebuild's marker) needs the id before it is made. It is taken from the sequence,
# as RebuildRequest does: one more than the highest is another change's when that one is made in between.
module ChangeIds
  def next_change_id = ChangeRequest.connection.select_value("SELECT nextval(pg_get_serial_sequence('change_requests', 'id'))").to_i
end

RSpec.configure { |config| config.include ChangeIds }
