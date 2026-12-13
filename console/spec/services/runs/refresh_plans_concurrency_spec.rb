require "rails_helper"

# The hourly refresh and a Refresh click at once (review R79-8): one plan per project, never two. Runs outside the test
# transaction so each thread commits on its own connection.
RSpec.describe "Runs.refresh_plans! under concurrency" do
  self.use_transactional_tests = false

  after { Run.where(job_type: "plan", root: "legacy/fleet").delete_all }

  it "starts one plan of a root when four callers refresh it at once" do
    gate = Concurrent::CountDownLatch.new(1)
    threads = Array.new(4) do
      Thread.new do
        gate.wait
        ActiveRecord::Base.connection_pool.with_connection { Runs.refresh_plans!(roots: [ "legacy/fleet" ], actor: Audit::SYSTEM).size }
      end
    end
    gate.count_down

    expect(threads.map(&:value).sort).to eq([ 0, 0, 0, 1 ])
    expect(Run.where(job_type: "plan", root: "legacy/fleet").count).to eq(1)
  end
end
