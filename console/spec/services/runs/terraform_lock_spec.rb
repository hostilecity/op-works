require "rails_helper"

# One apply at a time on a project's Terraform root (FR-S.1).
RSpec.describe Runs::TerraformLock do
  # Another worker: its own PostgreSQL session, outside Active Record (whose test connection is shared by threads).
  # pg_try_advisory_lock on the other session: true when it got the lock.
  def other_takes?(other) = other.exec_params("SELECT pg_try_advisory_lock(hashtext($1))", [ "terraform:fleet" ]).getvalue(0, 0) == "t"

  def other_worker
    # The same server and database as the test connection, whether it came from database.yml or DATABASE_URL.
    params = ActiveRecord::Base.connection.raw_connection.conninfo_hash.slice(:host, :port, :dbname, :user, :password).compact
    connection = PG.connect(**params)
    yield connection
  ensure
    connection&.close
  end

  it "holds the root for the apply and refuses a second apply at once, then frees it" do
    other_worker do |other|
      other.exec_params("SELECT pg_advisory_lock(hashtext($1))", [ "terraform:fleet" ])
      expect { described_class.hold("fleet") { raise "must not run" } }.to raise_error(Runs::Failure, /another apply holds the fleet Terraform root/) { expect(_1.reason).to eq("locked") }
      expect { |block| described_class.hold("shadetree", &block) }.to yield_control # another project's root is free
      other.exec_params("SELECT pg_advisory_unlock(hashtext($1))", [ "terraform:fleet" ])
    end

    held = false
    described_class.hold("fleet") do
      other_worker { |other| held = !other_takes?(other) }
    end
    expect(held).to be(true)
    other_worker { |other| expect(other_takes?(other)).to be(true) }
  end

  it "frees the root when the apply fails" do
    expect { described_class.hold("fleet") { raise "terraform failed" } }.to raise_error("terraform failed")
    other_worker { |other| expect(other_takes?(other)).to be(true) }
  end

  it "warns, never raises, when the lock was already gone or can't be released, so the apply's own ending stands (review R71-11)" do
    allow(Rails.logger).to receive(:warn)
    described_class.hold("fleet") { ActiveRecord::Base.connection.execute("SELECT pg_advisory_unlock_all()") }
    expect(Rails.logger).to have_received(:warn).with("[runs] the fleet Terraform lock was not held at release")

    connection = ActiveRecord::Base.connection
    allow(connection).to receive(:select_value).and_call_original
    allow(connection).to receive(:select_value).with(/pg_advisory_unlock/).and_raise(ActiveRecord::ConnectionNotEstablished)
    expect { described_class.hold("fleet") { raise "terraform failed" } }.to raise_error("terraform failed")
    expect(Rails.logger).to have_received(:warn).with("[runs] the fleet Terraform lock could not be released: ActiveRecord::ConnectionNotEstablished")
    connection.execute("SELECT pg_advisory_unlock_all()")
  end

  it "queues applies for one project behind each other in Solid Queue too" do
    run = Run.create!(job_type: "apply", parameters: { "project" => "fleet" }, project: "fleet", **Run.starter_columns(Audit::SYSTEM))
    expect(Runs::ApplyJob.new(run.id).concurrency_key).to eq("Runs::ApplyJob/apply:fleet")
    expect(Runs::ApplyJob.concurrency_limit).to eq(1)
  end
end
