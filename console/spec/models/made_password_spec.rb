require "rails_helper"

# A password the console makes (MADE-PASSWORD, AC-4.3): its secret's name, and that nothing prints it or replaces one.
RSpec.describe MadePassword do
  let(:operator) { create(:operator) }

  def services(user) = { "docker" => {}, "postgres" => { "app_user" => user, "app_databases" => %w[shop], "app_password" => { "secret" => "make" } } }

  def save!(name) = ServiceSecret.put!(name:, value: "one that is saved", actor: operator)

  it "is named after the app's user, by a name a secret can have" do
    long = "a" * 63
    expect([ "shop", "_shop", "stg_fleet", "ansible", "", nil, "No Good!", long ].map { described_class.next_name(services(_1)) })
      .to eq([ "SHOP_DB_PASSWORD", "SHOP_DB_PASSWORD", "STG_FLEET_DB_PASSWORD", "APP_ANSIBLE_DB_PASSWORD", "APP_DB_PASSWORD", "APP_DB_PASSWORD", "NOGOOD_DB_PASSWORD", "#{'A' * 40}_DB_PASSWORD" ])
      .and all(match(ServiceSecret::NAME))
  end

  it "takes the first free name, and none that an instance's services still name" do
    save!("SHOP_DB_PASSWORD")
    InstanceService.create!(tenant: "legacy/fleet", name: "db-1", state: "generated", commit_sha: "a" * 40, synced_at: Time.current,
                            services: { "postgres" => { "app_password" => { "secret" => "SHOP_DB_PASSWORD_2" } } })
    expect(described_class.next_name(services("shop"))).to eq("SHOP_DB_PASSWORD_3")
  end

  it "saves it sealed, audited by its name alone, and goes on to the next name when one was saved at that moment" do
    allow(described_class).to receive(:taken?).and_return(false) # looked before the other was saved
    before = save!("SHOP_DB_PASSWORD").box
    made = nil
    log = captured_log { made = described_class.make!(services("shop"), actor: operator) }
    expect(made).to have_attributes(secret_name: "SHOP_DB_PASSWORD_2", value: match(/\A[A-Za-z0-9]{32}\z/), user: "shop", databases: %w[shop])
    expect(ServiceSecret.find_by!(name: "SHOP_DB_PASSWORD").box).to eq(before)
    secret = ServiceSecret.find_by!(name: "SHOP_DB_PASSWORD_2")
    expect(secret).to have_attributes(value: made.value, set_by_label: operator.email)
    event = AuditEvent.order(:id).last
    expect([ event.action, event.changeset ]).to eq([ "service_secret.set", { "name" => secret.name, "replaced" => false, "made" => true } ])
    expect([ log, secret.box, AuditEvent.all.to_json, made.inspect, made.to_s, "#{[ made ]}" ].join).not_to include(made.value)
    expect(described_class.make!(services("shop"), actor: operator).value).not_to eq(made.value)
  end
end
