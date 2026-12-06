require "rails_helper"
require "fugit"

# Images (P3-BUILD, FR-3.1).
RSpec.describe Image do
  let(:run) { Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, **Run.starter_columns(Audit::SYSTEM)) }

  it "names each week's build after the week it starts, Sunday first, with -2, -3… for more in one week (R93-11)" do
    sunday = Time.utc(2026, 11, 22, 3) # the scheduled build: ISO week 48 starts the next day
    expect(described_class.next_version(sunday)).to eq("debian13-2026-w48")
    described_class.create!(version: "debian13-2026-w48", build_run: run)
    wednesday = Time.utc(2026, 11, 25, 14) # a Build now in the same week
    expect(described_class.next_version(wednesday)).to eq("debian13-2026-w48-2")
    expect(described_class.next_version(Time.utc(2026, 11, 29, 3))).to eq("debian13-2026-w49") # the next Sunday: clean
    described_class.create!(version: "debian13-2026-w48-2", build_run: run)
    described_class.create!(version: "debian13-2026-w48-4", build_run: run)
    expect(described_class.next_version(wednesday)).to eq("debian13-2026-w48-3")
    expect(described_class.next_version(Time.utc(2027, 1, 1))).to eq("debian13-2026-w53") # ISO weeks cross the year
  end

  it "keeps a built image's facts, and knows only its states" do
    expect { described_class.create!(version: "debian13-x", build_run: run, state: "built") }.to raise_error(ActiveRecord::StatementInvalid, /images_built_has_facts/)
    expect(described_class.new(version: "debian13-x", build_run: run, state: "promoted")).not_to be_valid
    expect(described_class.new(version: "Bad Name", build_run: run)).not_to be_valid
  end

  it "starts a build unless one is queued or running" do
    first = described_class.build!(actor: Audit::SYSTEM)
    expect(first).to have_attributes(job_type: "image_build", state: "queued", started_by_label: "system")
    expect(described_class.build!(actor: Audit::SYSTEM)).to be_nil
    first.update_columns(state: "failed", failure_reason: "interrupted", finished_at: Time.current)
    expect(described_class.build!(actor: Audit::SYSTEM)).to be_a(Run)
  end

  it "is built every Sunday by the schedule" do
    expect { ScheduledImageBuildJob.perform_now }.to change { Run.where(job_type: "image_build", started_by_type: "system").count }.by(1)
    schedule = YAML.load_file(Rails.root.join("config/recurring.yml")).dig("production", "build_image")
    expect(schedule).to eq("class" => "ScheduledImageBuildJob", "schedule" => "0 3 * * 0 Etc/UTC")
    expect(Fugit.parse(schedule["schedule"]).next_time(Time.utc(2026, 11, 18)).to_t.utc).to eq(Time.utc(2026, 11, 22, 3))
  end

  describe "promotion and retirement (P3-PROMOTE, FR-3.3)" do
    let(:operator) { Operator.create!(email: "ops@example.com", google_uid: "ops-1") }

    def built(version, built_at:, **more)
      described_class.create!(version:, build_run: run, state: "built", commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_sha256: "c" * 64,
                              ova_path: "/rails/storage/images/#{version}/#{version}.ova", built_at:, **more)
    end

    def instance(name, ovf_path, removed_at: nil)
      Instance.create!(project: "fleet", name:, address: "module.#{name}", ovf_path:, removed_at:)
    end

    it "makes the last promoted build the default, a candidate only once, audited with the one it replaced" do
      old, new = built("debian13-2026-w40", built_at: 9.weeks.ago), built("debian13-2026-w48", built_at: 1.day.ago)
      expect(described_class.default).to be_nil
      expect(old.promote!(actor: operator)).to be(true)
      expect(old.promote!(actor: operator)).to be(false)
      expect(new).to be_candidate
      expect(new.promote!(actor: operator)).to be(true)
      expect(described_class.default).to eq(new)
      expect(new.reload).to have_attributes(promoted_by_label: "ops@example.com", default?: true, candidate?: false)
      expect(AuditEvent.where(action: "image.promoted").order(:id).last.changeset).to eq("default" => [ "debian13-2026-w40", "debian13-2026-w48" ])
      failed = described_class.create!(version: "debian13-2026-w49", build_run: run, state: "failed", failure: "x")
      expect(failed.promote!(actor: operator)).to be(false)
      expect { failed.update_columns(promoted_at: Time.current) }.to raise_error(ActiveRecord::StatementInvalid, /images_promoted_is_built/)
    end

    it "retires only old builds that aren't the default, the newest, or used by an instance or a recent change" do
      default = built("debian13-2026-w30", built_at: 20.weeks.ago).tap { _1.promote!(actor: operator) }
      used = built("debian13-2026-w31", built_at: 19.weeks.ago)
      requested = built("debian13-2026-w32", built_at: 18.weeks.ago)
      gone_vm = built("debian13-2026-w33", built_at: 17.weeks.ago)
      unused = built("debian13-2026-w34", built_at: 16.weeks.ago)
      recent = built("debian13-2026-w46", built_at: 3.weeks.ago)
      newest = built("debian13-2026-w48", built_at: 1.day.ago)
      instance("fleet", used.ova_path)
      instance("old", gone_vm.ova_path, removed_at: 1.week.ago)
      values = { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "image_ovf" => requested.ova_path }
      ChangeRequest.propose!(project: "fleet", title: "x", files: [ { "write" => values } ], actor: operator)
      expect(described_class.retirable).to contain_exactly(gone_vm, unused)
      expect(described_class.retirable(now: 1.week.ago)).to contain_exactly(gone_vm, unused) # recent stays within the retention
      ChangeRequest.last.update!(state: "applied", updated_at: 2.days.ago)
      expect(described_class.retirable).to contain_exactly(gone_vm, unused, requested) # applied long ago: its plan has recorded the VM
      ChangeRequest.last.update!(state: "failed", merge_sha: "d" * 40, merged_at: 2.days.ago, updated_at: 2.days.ago)
      expect(described_class.retirable).to contain_exactly(gone_vm, unused) # merged, its apply failed: still pending (R114-1)
      ChangeRequest.last.update!(state: "applied", updated_at: 2.days.ago)
      expect(described_class.retirable).to contain_exactly(gone_vm, unused) # on main, in no state: a plan would still read it
      path = ChangeRequest.last.target_path
      retire = ChangeRequest.create!(project: "fleet", title: "Retire", kind: "retire", files: [ { "delete" => path } ], state: "applied", merge_sha: "e" * 40,
                                     merged_at: 1.day.ago, updated_at: 2.days.ago, **ChangeRequest.requested_by(operator))
      expect(retire.target_path).to eq(path)
      expect(described_class.retirable).to contain_exactly(gone_vm, unused, requested) # removed from main since
      expect([ default, newest, recent ]).to all(have_attributes(retired?: false))
      expect(gone_vm.instance_count).to eq(0)
      expect(used.instance_count).to eq(1)
    end

    it "retires under the lock only what is still retirable, and refuses a change naming a retired image (R114-6)" do
      built("debian13-2026-w48", built_at: 1.day.ago)
      old = built("debian13-2026-w30", built_at: 20.weeks.ago)
      instance("fleet", old.ova_path)
      expect(old.retire!).to be(false) # in use again since the list was read
      Instance.update_all(removed_at: Time.current)
      expect(old.retire!).to be(true)
      expect(old.reload).to have_attributes(retired?: true, candidate?: false)
      expect(AuditEvent.where(action: "image.retired").sole.changeset).to eq("ova_path" => [ old.ova_path, nil ])
      expect(old.retire!).to be(false)
      expect(old.promote!(actor: operator)).to be(false)
      values = { "name" => "stg-fleet", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "image_ovf" => old.ova_path }
      expect { ChangeRequest.propose!(project: "fleet", title: "x", files: [ { "write" => values } ], actor: operator) }
        .to raise_error(ActiveRecord::RecordInvalid, /name an image that was retired/)
    end

    it "keeps the image console.yml still names, and the retention it sets" do
      old = built("debian13-2026-w30", built_at: 20.weeks.ago)
      built("debian13-2026-w48", built_at: 1.day.ago)
      allow(Rails.configuration.x.console).to receive(:[]).and_call_original
      allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return({ ovf_path: old.ova_path })
      expect(described_class.retirable).to be_empty
      allow(Rails.configuration.x.console).to receive(:fetch).and_call_original
      allow(Rails.configuration.x.console).to receive(:fetch).with(:image_retention_weeks, 8).and_return(52)
      expect(described_class.retention).to eq(52.weeks)
    end
  end
end
