# The four legacy tenants, as TENANT-RENAME's migration leaves them (ADR 0023 point 7): the test database is loaded from
# schema.rb, which has no rows, so they're made once for the suite, committed, and every example's transaction sees them.
module TenantRows
  LEGACY = %w[homealert fleet shadetree platform].freeze

  module_function

  def ensure_legacy!
    LEGACY.each do |name|
      Tenant.find_or_create_by!(key: "legacy/#{name}") do |tenant|
        tenant.assign_attributes(name:, legacy: true, root: "tf-config/projects/#{name}", state_prefix: "projects/#{name}", root_written: true)
      end
    end
  end
end

# A new tenant's row for a spec, ready unless told otherwise. root_written: whether its own root is on main.
module TenantHelpers
  def new_tenant!(name, posture: "protected", vlan_id: nil, subnet: nil, state: "ready", root_written: false, **attributes)
    @tenant_sequence = (@tenant_sequence || 0) + 1
    vlan_id ||= { "protected" => 2700, "public" => 2800, "private" => 2900 }.fetch(posture) + @tenant_sequence
    subnet ||= "#{{ 'protected' => '10.27', 'public' => '10.28', 'private' => '10.29' }.fetch(posture)}.#{192 + (@tenant_sequence / 16)}.#{(@tenant_sequence % 16) * 16}/28"
    Tenant.new_tenant(name:, posture:, vlan_id:, subnet:, state:, root_written:, **attributes).tap(&:save!)
  end
end

RSpec.configure do |config|
  config.before(:suite) { TenantRows.ensure_legacy! }
  config.include TenantHelpers
end
