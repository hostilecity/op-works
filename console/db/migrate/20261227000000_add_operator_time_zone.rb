# LOCAL-TIME (FR-S.6; owner, 2026-12-26): the time zone each person sees times in, by its IANA name. Nil until their browser
# gives it, and UTC meanwhile.
class AddOperatorTimeZone < ActiveRecord::Migration[8.1]
  def change
    add_column :operators, :time_zone, :string, limit: 64
  end
end
