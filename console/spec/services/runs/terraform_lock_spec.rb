require "rails_helper"

# One apply at a time on a Terraform root (FR-S.1), locked by its path so a new and a legacy tenant of one name never share it.
RSpec.describe Runs::TerraformLock do
  # Another worker: its own PostgreSQL session, outside Active Record (whose test connection is shared by threads).
  # pg_try_advisory_lock on the other session: true when it got the lock.
  def other_takes?(other) = other.exec_params("SELECT pg_try_advisory_lock(hashtext($1))", [ "terraform:tf-config/projects/fleet" ]).getvalue(0, 0) == "t"

  def other_worker
    # The same server and database as the test connection, whether it came from database.yml or DATABASE_URL.
    params = ActiveRecord::Base.connection.raw_connection.conninfo_hash.slice(:host, :port, :dbname, :user, :password).compact
    connection = PG.connect(**params)
    yield connection
  ensure
    connection&.exec("SELECT pg_advisory_unlock_all()") # PostgreSQL frees a closed session's locks only some time after
    connection&.close
  end

  it "holds the root for the apply and refuses a second apply at once, then frees it" do
    other_worker do |other|
      other.exec_params("SELECT pg_advisory_lock(hashtext($1))", [ "terraform:tf-config/projects/fleet" ])
      expect { described_class.hold("legacy/fleet") { raise "must not run" } }.to raise_error(Runs::Failure, %r{another apply holds the tf-config/projects/fleet Terraform root}) { expect(_1.reason).to eq("locked") }
      expect { |block| described_class.hold("legacy/shadetree", &block) }.to yield_control # another root is free
      expect { |block| described_class.hold("fleet", &block) }.to yield_control # a new tenant of the same name: tf-config/tenants/fleet
      other.exec_params("SELECT pg_advisory_unlock(hashtext($1))", [ "terraform:tf-config/projects/fleet" ])
    end

    held = false
    described_class.hold("legacy/fleet") do
      other_worker { |other| held = !other_takes?(other) }
    end
    expect(held).to be(true)
    other_worker { |other| expect(other_takes?(other)).to be(true) }
  end

  it "takes and frees the lock each time, also in a job, where Active Record answers a repeated question from its cache" do
    held = []
    ActiveRecord::Base.cache do
      2.times { described_class.hold("legacy/fleet") { other_worker { |other| held << !other_takes?(other) } } }
      other_worker { |other| expect(other_takes?(other)).to be(true) }
    end
    expect(held).to eq([ true, true ])
  end

  it "frees the root when the apply fails" do
    expect { described_class.hold("legacy/fleet") { raise "terraform failed" } }.to raise_error("terraform failed")
    other_worker { |other| expect(other_takes?(other)).to be(true) }
  end

  it "warns, never raises, when the lock was already gone or can't be released, so the apply's own ending stands (review R71-11)" do
    allow(Rails.logger).to receive(:warn)
    # PostgreSQL answers the unlock of a lock this session no longer holds with a WARNING, which libpq prints to stderr:
    # captured here, so it is checked and kept out of the CI log.
    raw = ActiveRecord::Base.connection.raw_connection
    notices = []
    begin
      previous = raw.set_notice_receiver { notices << _1.result_error_message }
      described_class.hold("legacy/fleet") { ActiveRecord::Base.connection.execute("SELECT pg_advisory_unlock_all()") }
    ensure
      raw.set_notice_receiver(&previous)
    end
    expect(Rails.logger).to have_received(:warn).with("[runs] the tf-config/projects/fleet Terraform lock was not held at release")
    expect(notices).to contain_exactly(a_string_including("you don't own a lock of type ExclusiveLock"))

    connection = ActiveRecord::Base.connection
    allow(connection).to receive(:select_value).and_call_original
    allow(connection).to receive(:select_value).with(/pg_advisory_unlock/).and_raise(ActiveRecord::ConnectionNotEstablished)
    expect { described_class.hold("legacy/fleet") { raise "terraform failed" } }.to raise_error("terraform failed")
    expect(Rails.logger).to have_received(:warn).with("[runs] the tf-config/projects/fleet Terraform lock could not be released: ActiveRecord::ConnectionNotEstablished")
    connection.execute("SELECT pg_advisory_unlock_all()")
  end

  it "queues applies for one root behind each other in Solid Queue too, by its path" do
    run = Run.create!(job_type: "apply", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", **Run.starter_columns(Audit::SYSTEM))
    expect(Runs::ApplyJob.new(run.id).concurrency_key).to eq("Runs::ApplyJob/apply:tf-config/projects/fleet")
    expect(Runs::ApplyJob.concurrency_limit).to eq(1)
  end
end
