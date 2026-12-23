require "rails_helper"

# Whether the console could sign in to an instance made now, and which have an earlier key (CONSOLE-SSH-KEY).
RSpec.describe Integrations::InstanceAccess do
  def instance!(name, key, **) = Instance.create!(tenant: "legacy/fleet", name:, address: "module.#{name}", in_git: true, in_state: true, console_key: key, **)

  it "refuses without a key, and with one that failed its last test, but not one still to be tested" do
    expect(described_class.refusal).to eq("Instance access isn't set up, so the console couldn't sign in to the instance")
    vm_access!
    expect(described_class.refusal).to be_nil
    vm_access!(state: "failed")
    expect(described_class.refusal).to eq("Instance access failed its last test, so the console couldn't sign in to the instance")
    Integration.for("vm_access").update_columns(last_check_state: nil)
    expect(described_class.refusal).to be_nil
  end

  it "says a key's fingerprint as ssh-keygen does, from its last passed test, before and after its words changed" do
    vm_access!
    Dir.mktmpdir do |dir|
      File.write("#{dir}/key.pub", public_key)
      expect(IO.popen([ "ssh-keygen", "-l", "-f", "#{dir}/key.pub" ], &:read).split[1]).to eq(described_class.current)
    end
    Integration.for("vm_access").update_columns(check_results: [ { "ok" => true, "text" => "An unencrypted Ed25519 key" },
                                                                 { "ok" => true, "text" => "Its public key, for admin_ssh_public_keys and each instance's authorized_keys: #{public_key} homelab-console-worker" } ])
    expect(described_class.current).to eq(console_key)
    vm_access!(state: "failed")
    expect(described_class.current).to be_nil
  end

  it "finds the current instances with an earlier key, and none while it isn't known" do
    instance!("web-1", console_key(:second))
    instance!("db-1", console_key)
    instance!("app-1", nil)
    instance!("old-1", console_key(:second), removed_at: Time.current)
    expect(described_class.with_earlier_key).to be_empty
    vm_access!
    expect(described_class.with_earlier_key.map(&:name)).to eq([ "web-1" ])
  end
end
