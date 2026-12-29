# The four legacy tenants, as TENANT-RENAME's migration leaves them (ADR 0023 point 7): the test database is loaded from
# schema.rb, which has no rows, so db/seeds.rb's are made once for the suite, committed, and every example's
# transaction sees them.
# A new tenant's row for a spec, ready unless told otherwise. root_written: whether its own root is on main.
module TenantHelpers
  # config/console.yml's console_vm for this example, whichever tenant main's names: the console's own instance moves by
  # hand (CONSOLE-MOVE), and no spec should fail for it. Returns it.
  def console_vm_in!(tenant = "legacy/platform")
    { tenant:, name: "console" }.tap { |vm| allow(Rails.configuration.x).to receive(:console).and_return(Rails.configuration.x.console.merge(console_vm: vm)) }
  end

  # Without a deploy key, which its requests then don't ask for (SSH-KEYS).
  def new_tenant!(name, posture: "protected", vlan_id: nil, subnet: nil, state: "ready", root_written: false, **attributes)
    @tenant_sequence = (@tenant_sequence || 0) + 1
    vlan_id ||= { "protected" => 2700, "public" => 2800, "private" => 2900 }.fetch(posture) + @tenant_sequence
    subnet ||= "#{{ 'protected' => '10.27', 'public' => '10.28', 'private' => '10.29' }.fetch(posture)}.#{192 + (@tenant_sequence / 16)}.#{(@tenant_sequence % 16) * 16}/28"
    Tenant.new_tenant(name:, posture:, vlan_id:, subnet:, state:, root_written:, deploy_key_not_needed: true, **attributes).tap(&:save!)
  end

  # A VM of a legacy tenant already on its mapped ADR 0021 tenant's port group (TENANT-RENAME): the one case in which its
  # legacy root keeps the tenant lookup after TENANT-CREATE's hand edit (ADR 0023 point 1), so an in-place move still
  # works there (MoveRequest#lookup_kept?).
  def mapped_vm!(legacy_key = "legacy/fleet", name: "kept")
    Instance.create!(tenant: legacy_key, name:, address: "module.#{name}", in_git: true, in_state: true, network: Generated::InstanceFile::TENANT, observed_at: Time.current)
  end

  # The state bucket integration, set up with its prefixes (TENANT-CREATE: Create tenant and Write its root need
  # tenants/). Its key isn't read by the web app; any service account key file does.
  def state_bucket!(prefixes: "projects/, tenants/", actor: create(:operator))
    key = { type: "service_account", private_key_id: "0123456789abcdef0123456789abcdef01234567", private_key: "-----BEGIN PRIVATE KEY-----\nx\n-----END PRIVATE KEY-----\n",
            client_email: "state@example.iam.gserviceaccount.com" }.to_json
    Integration.transaction { Integration.for("state_bucket").change!(settings: { bucket: "tf-state-example", prefixes: }, secret: key, actor:) }
  end
end

RSpec.configure do |config|
  # All four whatever the checkout holds: the examples are written against them (db/seeds.rb seeds only those on main).
  config.before(:suite) { Tenant::LEGACY_NAMES.each { Tenant.legacy_row!(_1) } }
  config.include TenantHelpers
end
