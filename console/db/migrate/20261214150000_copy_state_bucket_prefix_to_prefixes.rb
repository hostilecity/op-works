# TENANT-CREATE (#246) renamed the state bucket integration's prefix setting to prefixes, a list, and an integration
# saved before it held only prefix: Settings showed it as not set up and every Terraform run refused to start. Each such
# integration gets prefixes: [prefix], as Integrations::Catalog.prefixes stores what an operator types (a sorted array).
# prefix is kept, so down is exact; the next save in Settings drops it, as it drops any setting the catalog doesn't
# name. Plain SQL on the jsonb column: settings aren't encrypted (only credential_box is, and its context doesn't name
# the prefix, so the saved key still opens).
class CopyStateBucketPrefixToPrefixes < ActiveRecord::Migration[8.1]
  def up
    execute(<<~SQL.squish)
      UPDATE integrations SET settings = settings || jsonb_build_object('prefixes', jsonb_build_array(settings->'prefix'))
      WHERE provider = 'state_bucket' AND settings ? 'prefix' AND NOT settings ? 'prefixes'
        AND jsonb_typeof(settings->'prefix') = 'string' AND settings->>'prefix' <> ''
    SQL
  end

  # Only what up made: prefixes that are exactly [prefix]. One saved in Settings since holds no prefix, and stays.
  def down
    execute(<<~SQL.squish)
      UPDATE integrations SET settings = settings - 'prefixes'
      WHERE provider = 'state_bucket' AND settings ? 'prefix' AND settings->'prefixes' = jsonb_build_array(settings->'prefix')
    SQL
  end
end
