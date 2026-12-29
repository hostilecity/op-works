# Rotating a key that is on every instance (SSH-KEYS): the fingerprint of the one it takes the place of, which stays until it is removed.
class RotateSshKeys < ActiveRecord::Migration[8.1]
  def change = add_column(:ssh_keys, :replaces, :string, limit: 64)
end
