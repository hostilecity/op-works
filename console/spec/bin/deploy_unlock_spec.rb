require "rails_helper"
require "open3"

# bin/deploy-unlock, the Deploy workflow's clean-up of Kamal's lock after a cancel, against a stand-in for kamal.
RSpec.describe "bin/deploy-unlock" do
  let(:dir) { Dir.mktmpdir }

  before do
    File.write("#{dir}/kamal", <<~SH)
      #!/bin/sh
      echo "$*" >> "#{dir}/calls"
      case "$*" in
        "lock status") printf '%s\\n' "$FAKE_STATUS"; exit "${FAKE_EXIT:-0}" ;;
        "lock release") exit "${FAKE_RELEASE:-0}" ;;
      esac
    SH
    File.chmod(0o755, "#{dir}/kamal")
  end

  after { FileUtils.remove_entry(dir) }

  def unlock(status, **env)
    FileUtils.rm_f("#{dir}/calls")
    output, result = Open3.capture2e({ "PATH" => "#{dir}:#{ENV.fetch('PATH')}", "FAKE_STATUS" => status }.merge(env.transform_keys(&:to_s)), Rails.root.join("bin/deploy-unlock").to_s, "Deploy run 12-1")
    expect(result).to be_success, output
    [ output, File.readlines("#{dir}/calls", chomp: true).include?("lock release") ]
  end

  def held(owner) = "Locked by: #{owner} at 2026-12-22T07:00:00Z\nVersion: abc\nMessage: Automatic deploy lock"

  it "releases a lock this run took, and no other's" do
    expect(unlock(held("Deploy run 12-1")).last).to be(true)
    [ held("Deploy run 12-10"), held("Deploy run 112-1"), held("Deploy run 12-2"), held("Ryan"), "There is no deploy lock" ].each { expect(unlock(_1).last).to be(false), _1 }
  end

  it "only warns when it can't read or release the lock" do
    expect(unlock("", FAKE_EXIT: "1")).to match([ /::warning::couldn't read/, false ])
    expect(unlock(held("Deploy run 12-1"), FAKE_RELEASE: "1")).to match([ /::warning::couldn't release/, true ])
  end

  # The words it looks for are Kamal's own.
  it "matches what the pinned Kamal writes in its lock" do
    source = Pathname(Gem.loaded_specs.fetch("kamal").full_gem_path).join("lib/kamal")
    expect(source.join("commands/lock.rb").read).to include("Locked by: \#{locked_by} at \#{Time.now", "Kamal::Git.user_name")
    expect(source.join("git.rb").read).to include("`git config user.name`")
  end
end
