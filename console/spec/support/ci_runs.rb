# CI on a change's pull request, as GitHub's Actions API lists it (Integrations::Github#check_states): every workflow
# Integrations::Github::REQUIRED names answers with the runs given, one list per look in turn (the last one repeats);
# workflows: { "console-ci.yml" => [list, ...] } answers one workflow differently. Each run is the change's own (its head,
# branch, repository and event) unless it says otherwise. Returns the stubs.
module CiRuns
  def stub_ci(*answers, branch: "console/change-1", head: "b" * 40, workflows: {})
    Integrations::Github::REQUIRED.values.map do |file|
      responses = workflows.fetch(file, answers).map do |runs|
        runs = runs.map { { head_sha: head, event: "pull_request", head_branch: branch, head_repository: { full_name: "hostilecity/op-works" } }.merge(_1) }
        { status: 200, body: { total_count: runs.size, workflow_runs: runs }.to_json }
      end
      stub_request(:get, "https://api.github.com/repos/hostilecity/op-works/actions/workflows/#{file}/runs?head_sha=#{head}&branch=#{CGI.escape(branch)}&event=pull_request&per_page=100")
        .to_return(*responses)
    end
  end

  def ci_passed = [ { status: "completed", conclusion: "success" } ]

  # Runs a parked run's job again and again, the clock moved on by each wait, until the run isn't parked: what Solid
  # Queue does with the job RunJob enqueues again (Runs::Parked). Returns how many times it parked. late: how long past
  # its time each comes back, as when Solid Queue keeps a due job blocked behind its concurrency key, or no worker is
  # free or up; with the queue holding the job meanwhile (solid_queue_job), recovery runs before each comes back.
  def until_unparked(job_class, run, limit: 200, late: 0)
    job_class.perform_now(run.id)
    limit.times do |looks|
      return looks unless run.reload.parked?

      travel_to(run.parked_until + late)
      Runs.recover_interrupted! if late.positive?
      job_class.perform_now(run.id)
    end
    raise "still parked after #{limit} looks"
  end

  # Solid Queue's jobs table, which the test database doesn't have (production keeps it in the queue database): created
  # inside the example's transaction, so it goes when the example ends.
  def solid_queue_jobs_table
    connection = SolidQueue::Job.connection
    connection.create_table(:solid_queue_jobs) do |t|
      t.string :queue_name, null: false, default: "runs"
      t.string :class_name, null: false, default: "RunJob"
      t.string :active_job_id
      t.datetime :finished_at
      t.timestamps default: -> { "CURRENT_TIMESTAMP" }
    end
    connection.schema_cache.clear_data_source_cache!("solid_queue_jobs")
    SolidQueue::Job.reset_column_information
  end

  # The queue holding a run's job, not finished (scheduled, or blocked by its concurrency key): what retry_job leaves.
  def solid_queue_job(run, finished: false)
    solid_queue_jobs_table unless SolidQueue::Job.table_exists?
    SolidQueue::Job.connection.execute(SolidQueue::Job.sanitize_sql([ "INSERT INTO solid_queue_jobs (active_job_id, finished_at) VALUES (?, ?)", run.queued_job_id, (Time.current if finished) ]))
  end
end

RSpec.configure do |config|
  config.include CiRuns
  # A table made by solid_queue_jobs_table went with its example's transaction: forget having seen it.
  config.after do
    SolidQueue::Job.connection.schema_cache.clear_data_source_cache!("solid_queue_jobs")
    SolidQueue::Job.reset_column_information
  end
end
