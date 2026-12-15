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
  # Queue does with the job RunJob enqueues again (Runs::Parked). Returns how many times it parked.
  def until_unparked(job_class, run, limit: 200)
    job_class.perform_now(run.id)
    limit.times do |looks|
      return looks unless run.reload.parked?

      travel_to(run.parked_until)
      job_class.perform_now(run.id)
    end
    raise "still parked after #{limit} looks"
  end
end

RSpec.configure { |config| config.include CiRuns }
