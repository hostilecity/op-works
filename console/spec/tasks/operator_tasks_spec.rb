require "rails_helper"
require "rake"

# The command-line tasks of P1-ACCESS: the allowlist (the first operator is added this way) and the console-only reset
# of a lost authenticator.
RSpec.describe "Operator tasks" do
  before(:all) do
    Rails.application.load_tasks if Rake::Task.tasks.none? { |task| task.name == "operators:allow" }
  end

  def run(name, env: {}, args: [])
    task = Rake::Task[name]
    task.reenable
    output = StringIO.new
    original = $stdout
    $stdout = output
    ClimateControl.modify(env) { task.invoke(*args) }
    output.string
  ensure
    $stdout = original
  end

  # ENV for one block, without a gem.
  module ClimateControl
    def self.modify(env)
      saved = env.keys.to_h { |key| [ key, ENV[key] ] }
      env.each { |key, value| ENV[key] = value }
      yield
    ensure
      saved.each { |key, value| ENV[key] = value }
    end
  end

  it "allows, lists and removes an email" do
    expect(run("operators:list")).to include("The allowlist is empty")
    expect(run("operators:allow", env: { "EMAIL" => " Someone@Example.com " })).to eq("Allowed someone@example.com.\n")
    expect(run("operators:list")).to eq("someone@example.com  never signed in\n")
    Operator.create!(email: "someone@example.com", google_uid: "1", last_signed_in_at: Time.utc(2026, 12, 2, 14, 5))
    expect(run("operators:list")).to eq("someone@example.com  last signed in 2026-12-02T14:05:00Z\n")
    Operator.create!(email: "someone@example.com", google_uid: "2", last_signed_in_at: Time.utc(2026, 11, 1)) # an older account
    expect(run("operators:list")).to eq("someone@example.com  last signed in 2026-12-02T14:05:00Z\n")
    expect(run("operators:disallow", env: { "EMAIL" => "someone@example.com" })).to eq("Removed someone@example.com.\n")
    expect(OperatorAllowlistEntry.count).to eq(0)
  end

  it "refuses a bad email, a duplicate, a missing EMAIL and an unknown removal" do
    expect { run("operators:allow", env: { "EMAIL" => "not-an-email" }) }.to raise_error(SystemExit).and output(/Not allowed: Email is invalid/).to_stderr
    run("operators:allow", env: { "EMAIL" => "a@example.com" })
    expect { run("operators:allow", env: { "EMAIL" => "a@example.com" }) }.to raise_error(SystemExit).and output(/has already been taken/).to_stderr
    expect { run("operators:allow", env: { "EMAIL" => nil }) }.to raise_error(SystemExit).and output(/Usage/).to_stderr
    expect { run("operators:disallow", env: { "EMAIL" => nil }) }.to raise_error(SystemExit).and output(/Usage/).to_stderr
    expect { run("operators:disallow", env: { "EMAIL" => "b@example.com" }) }.to raise_error(SystemExit).and output(/not on the allowlist/).to_stderr
  end

  it "resets a second factor from the console only, and says when there is nothing to reset" do
    operator = create(:operator)
    enrol_second_factor(operator)
    expect(run("second_factor:reset", env: { "EMAIL" => operator.email })).to include("Reset the second factor of #{operator.email}.")
    expect(operator.reload.second_factor).to be_nil
    expect { run("second_factor:reset", args: [ operator.email ]) }.to raise_error(SystemExit).and output(/Nothing reset: .* has no second factor/).to_stderr
    expect { run("second_factor:reset", env: { "EMAIL" => nil }) }.to raise_error(SystemExit).and output(/Usage/).to_stderr
  end
end
