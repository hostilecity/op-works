require "rails_helper"

# P1-RUNS acceptance, part 1: only the listed job types exist, and a parameter that fails its schema is refused before
# the job is queued (FR-S.1, ADR 0003).
RSpec.describe Runs do
  include ActiveJob::TestHelper

  let(:operator) { create(:operator) }

  # Every job type arrives in a later issue; these examples make one available to see what start! does then.
  def available(job_class) = allow(job_class).to receive(:arrives_in).and_return(nil)

  it "has exactly the job types of FR-S.1, each its own job class with a parameter schema, and nothing else" do
    expect(described_class.job_types).to eq(%w[plan propose apply image_build service_check service_propose service_apply service_install restore_test size_check backup_check restore integration_check fleet_retire alias_sync repository_read tenant_assign tenant_unassign pull_close abandon pull_reconcile postgres_read postgres_maintenance postgres_upgrade backup_now runner_read runner_restart services_restart tunnel_read volumes reboot maintenance docker_read docker_prune container_logs system_disk old_copy power ssh_keys ssh_keys_read console_key])
    expect(described_class.job_classes.values.map(&:job_type)).to eq(described_class.job_types)
    expect(described_class.job_classes.values).to all(be < RunJob)
    expect(RunJob.descendants.map(&:job_type).compact.sort).to eq(described_class.job_types.sort) # no stray job class
    # Each acts on what its parameters name; a read of OPNsense's aliases (alias_sync) or GitHub's repositories (repository_read) and the sweep of the console's pull
    # requests (pull_reconcile) each act on one fixed thing.
    expect(described_class.job_classes.except("alias_sync", "repository_read", "pull_reconcile", "console_key").values.map { |job| job.parameter_schema.names }).to all(be_present)
    expect([ Runs::AliasSyncJob, Runs::RepositoryReadJob, Runs::PullReconcileJob ].map { _1.parameter_schema.names }).to eq([ [], [], [] ])
  end

  it "keeps a retired job type's runs valid, but starts none (FLEET-AGENT-SERVICE)" do
    expect { described_class.start!(job_type: "fleet_preregister", parameters: {}, actor: operator) }.to raise_error(Runs::Refused, "job_type is not a job type")
    old = Run.create!(job_type: "fleet_preregister", parameters: { "tenant" => "legacy/fleet", "change_request" => 1 }, state: "succeeded", **Run.starter_columns(operator))
    expect(old.update(summary: "kept")).to be(true)
  end

  it "refuses a job type that isn't listed, and the database refuses one too" do
    expect { described_class.start!(job_type: "shell", parameters: {}, actor: operator) }
      .to raise_error(Runs::Refused, "job_type is not a job type")
    expect do
      Run.transaction(requires_new: true) do
        Run.connection.execute("INSERT INTO runs (job_type, started_by_type, started_by_label, created_at, updated_at) VALUES ('shell', 'system', 'system', now(), now())")
      end
    end.to raise_error(ActiveRecord::StatementInvalid, /runs_job_type_listed/)
  end

  it "refuses a job type whose work arrives in a later issue, saying which, with nothing queued" do
    allow(Runs::RestoreTestJob).to receive(:arrives_in).and_return("P9-LATER") # every job type has arrived; this one pretends not to
    expect { described_class.start!(job_type: "restore_test", parameters: {}, actor: operator) }
      .to raise_error(Runs::Refused, "job_type restore_test is not available until P9-LATER")
    expect(Run.count).to eq(0)
    expect(enqueued_jobs).to be_empty
  end

  describe "parameters" do
    before { described_class.job_classes.each_value { available(_1) } }

    def refused(job_type, parameters, **options)
      runs, jobs = Run.count, enqueued_jobs.size
      expect { described_class.start!(job_type:, parameters:, actor: operator, **options) }.to raise_error(Runs::Refused) { |e| yield e.errors }
      expect([ Run.count, enqueued_jobs.size ]).to eq([ runs, jobs ]) # nothing created, nothing queued
    end

    it "refuses an unknown parameter, a missing one, and values of the wrong kind, before anything is queued" do
      refused("plan", { root: "legacy/fleet", command: "rm -rf /" }) { expect(_1).to eq("command" => "is not a parameter of this job type") }
      refused("plan", {}) { expect(_1).to eq("root" => "is required") }
      refused("plan", { root: "nonexistent" }) { expect(_1).to eq("root" => "is not a Terraform root") }
      refused("plan", { root: "fleet" }) { expect(_1).to eq("root" => "is not a Terraform root") } # a legacy tenant's key is legacy/fleet
      refused("plan", { root: [ "legacy/fleet" ] }) { expect(_1).to eq("root" => "is not a Terraform root") }
      refused("size_check", { tenant: "network", instance: "web" }) { expect(_1).to eq("tenant" => "is not a tenant") }
      refused("size_check", { tenant: "legacy/../x", instance: "web" }) { expect(_1).to eq("tenant" => "is not a tenant") }
      refused("service_check", { tenant: "legacy/fleet", instance: "web; rm -rf /" }) do
        expect(_1.keys).to eq(%w[instance])
        expect(_1.values).to all(include("lowercase letters"))
      end
      refused("image_build", { image: "ubuntu" }) { expect(_1).to eq("image" => "must be one of debian13, ubuntu2604") }
      refused("plan", "root=legacy/fleet") { expect(_1).to eq("parameters" => "must be a set of named values") }
      refused("plan", { root: "legacy/fleet" }, commit_sha: "main") { expect(_1).to eq("commit_sha" => "must be a full commit id") }
    end

    it "lets propose and apply name only a change of their root, in the state they act on" do
      change = ChangeRequest.create!(root: "legacy/fleet", title: "Add stg-fleet", files: [ { "delete" => "tf-config/projects/fleet/instance_old.tf" } ], kind: "retire", **ChangeRequest.requested_by(operator))
      refused("propose", { root: "legacy/fleet", change_request: "12abc" }) { expect(_1).to eq("change_request" => "is not a change request") }
      refused("apply", { root: "legacy/fleet", change_request: change.id }) { expect(_1).to eq("change_request" => "is proposing, not applying") }
      refused("propose", { root: "legacy/shadetree", change_request: change.id }) { expect(_1).to eq("change_request" => "is for another root") }
      expect(described_class.start!(job_type: "propose", parameters: { root: "legacy/fleet", change_request: change.id.to_s }, actor: operator).parameters)
        .to eq("root" => "legacy/fleet", "change_request" => change.id)
    end

    it "takes request parameters as they come: the schema is the filter (review R71-15)" do
      parameters = ActionController::Parameters.new(root: "legacy/fleet")
      expect(described_class.start!(job_type: "plan", parameters:, actor: operator).parameters).to eq("root" => "legacy/fleet")
      refused("plan", ActionController::Parameters.new(root: "legacy/fleet", extra: "x")) { expect(_1).to eq("extra" => "is not a parameter of this job type") }
    end

    it "creates the run and queues its own job class once committed, with secrets by name only" do
      run = described_class.start!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, actor: operator, commit_sha: "a" * 40, secret_names: %w[vsphere_password vsphere_password])
      expect(run).to have_attributes(job_type: "plan", state: "queued", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet",
                                     secret_names: [ "vsphere_password" ], started_by_type: "operator", started_by_label: operator.email)
      expect(Runs::PlanJob).to have_been_enqueued.with(run.id).on_queue("runs")
      expect(run.reload.queued_job_id).to eq(enqueued_jobs.last["job_id"])
    end

    it "queues nothing until the transaction that started the run commits" do
      Run.transaction do
        described_class.start!(job_type: "plan", parameters: { root: "legacy/fleet" }, actor: operator)
        expect(enqueued_jobs).to be_empty
      end
      # The run's job, and the refresh for pages showing runs (P1-OVERVIEW), both after commit.
      expect(enqueued_jobs.pluck("job_class")).to contain_exactly("Runs::PlanJob", "Turbo::Streams::BroadcastStreamJob")
    end

    it "records the system as the starter of a scheduled run" do
      run = described_class.start!(job_type: "plan", parameters: { root: "legacy/fleet" }, actor: Audit::SYSTEM)
      expect(run).to have_attributes(started_by_type: "system", started_by_id: nil, started_by_label: "system")
      expect { described_class.start!(job_type: "plan", parameters: { root: "legacy/fleet" }, actor: "cron") }.to raise_error(ArgumentError)
    end
  end

  describe "recovery of a run that never got its job (review R71-13)" do
    let(:now) { Time.current }

    def queued(**attributes) = Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", **Run.starter_columns(operator), **attributes)

    it "ends a queued run with no job after a while as not_queued, and leaves a queued run with a job, or a recent one" do
      lost = queued(created_at: now - 20.minutes)
      waiting = queued(created_at: now - 20.minutes, queued_job_id: SecureRandom.uuid)
      recent = queued(created_at: now - 1.minute)
      expect(described_class.recover_interrupted!(now:)).to eq(1)
      expect(lost.reload).to have_attributes(state: "failed", failure_reason: "not_queued")
      expect(lost.log_lines.sole.text).to start_with("Not queued:")
      expect(AuditEvent.where(action: "run.finished").sole.changeset).to eq("state" => %w[queued failed], "reason" => "not_queued")
      expect([ waiting.reload.state, recent.reload.state ]).to eq(%w[queued queued])
    end

    # A restored database (OPS-CONSOLE-RECOVERY): its queued runs' jobs were in a queue that's gone.
    it "ends a queued run of any type whose job the queue lost, so the next one like it can start, and leaves one whose job waits" do
      solid_queue_jobs_table
      SolidQueue::Job.connection.create_table(:solid_queue_failed_executions) { |t| t.bigint :job_id }
      SolidQueue::FailedExecution.reset_column_information
      change = ChangeRequest.create!(root: "legacy/fleet", title: "Retire web-1", kind: "retire", state: "proposing", files: [ { "delete" => "tf-config/projects/fleet/instance_web-1.tf" } ],
                                     **ChangeRequest.requested_by(operator))
      propose = Run.create!(job_type: "propose", parameters: { "root" => "legacy/fleet", "change_request" => change.id }, root: "legacy/fleet", queued_job_id: SecureRandom.uuid, **Run.starter_columns(operator))
      sweep = Run.create!(job_type: "pull_reconcile", parameters: {}, queued_job_id: SecureRandom.uuid, **Run.starter_columns(operator))
      waiting = queued(queued_job_id: SecureRandom.uuid)
      solid_queue_job(waiting)
      expect(described_class.reconcile_pulls!(actor: operator)).to be_nil

      expect(described_class.recover_interrupted!(now:)).to eq(2)
      expect([ propose, sweep ].map { _1.reload.failure_reason }).to eq(%w[not_queued not_queued])
      expect(sweep.log_lines.sole.text).to eq("Not started: its job was lost while it waited.")
      expect(change.reload).to have_attributes(state: "failed")
      expect(waiting.reload).to be_queued
      expect(described_class.reconcile_pulls!(actor: operator)).to be_queued
    ensure
      SolidQueue::FailedExecution.reset_column_information
    end

    it "leaves one the worker took as it was being ended" do
      solid_queue_jobs_table
      SolidQueue::Job.connection.create_table(:solid_queue_failed_executions) { |t| t.bigint :job_id }
      SolidQueue::FailedExecution.reset_column_information
      taken = queued(queued_job_id: SecureRandom.uuid)
      allow(Run).to receive(:lock).and_wrap_original do |original|
        Run.where(id: taken.id).update_all(state: "running", heartbeat_at: now)
        original.call
      end
      expect(described_class.recover_interrupted!(now:)).to eq(0)
      expect(taken.reload).to be_running
    ensure
      SolidQueue::FailedExecution.reset_column_information
    end

    it "never flips a run that already ended: finish! applies only from the state it expects (review R71-2)" do
      run = queued(state: "running", started_at: now, heartbeat_at: now - 5.minutes)
      expect(described_class.recover_interrupted!(now:)).to eq(1)
      expect(run.reload.finish!("succeeded")).to be(false) # the job finishing after recovery ended its run
      expect(run.reload).to have_attributes(state: "failed", failure_reason: "interrupted")
      expect(AuditEvent.where(action: "run.finished").count).to eq(1)
    end
  end
end
