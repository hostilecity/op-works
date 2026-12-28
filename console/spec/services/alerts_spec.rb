require "rails_helper"
require "net/smtp"

# Alerts by email (P1-DEPLOY, NFR-3).
RSpec.describe Alerts do
  include ActionMailer::TestHelper

  around do |example|
    saved = ENV["ALERT_EMAIL"]
    ENV["ALERT_EMAIL"] = "ops@example.com"
    example.run
  ensure
    ENV["ALERT_EMAIL"] = saved
  end

  # LOCAL-TIME: the body is written in UTC, and a mail has no hover.
  it "says its times in the zone of whoever it goes to, with UTC after them" do
    raised = lambda do
      described_class.raise!(key: SecureRandom.hex(4), subject: "Backups", body: "The newest dump is from 2026-12-02 02:00:05 UTC: overdue. Due on Sundays at 03:00 UTC.")
      ActionMailer::Base.deliveries.last.body.to_s
    end
    expect(raised.()).to include("from 2026-12-02 02:00:05 UTC: overdue")
    create(:operator, email: "jane@example.com", time_zone: "America/New_York")
    expect(raised.()).to include("from 1 Dec 21:00:05 New York time (2026-12-02 02:00:05 UTC): overdue. Due on Sundays at 03:00 UTC.")
    create(:operator, email: "ops@example.com", time_zone: "Asia/Tokyo")
    expect(raised.()).to include("from 2 Dec 11:00:05 Tokyo time (")
    Operator.latest_for_email("ops@example.com").update!(time_zone: nil)
    create(:operator, email: "joe@example.com", time_zone: "Europe/London")
    expect(raised.()).to include("from 2026-12-02 02:00:05 UTC: overdue")
  end

  it "links to where it is dealt with, and says its days in that zone too" do
    instance = Instance.create!(tenant: "legacy/shadetree", name: "db-1", address: "module.db-1", in_git: true, in_state: true)
    disks, backups = Rails.application.routes.url_helpers.then { [ _1.instance_path(instance, tab: "disks"), _1.instance_path(instance, tab: "postgres", anchor: "backups") ] }
    image = Image.create!(family: "debian13", version: "debian13-2026-w50", state: "failed", gates: { "boot" => "failed" }, build_run: Run.create!(job_type: "image_build", state: "failed", failure_reason: "error", parameters: { "image" => "debian13" }, **Run.starter_columns(Audit::SYSTEM)), commit_sha: "a" * 40)
    { "integration.cloudflare.failed" => "/settings/integrations/cloudflare/edit", "images.debian13.overdue" => "/images", "images.debian13.gate_failed" => "/images/#{image.id}", "images.ubuntu2604.gate_failed" => "/images",
      "sizes.db-1.0123456789abcdef" => disks, "backups.db-1" => backups, "restore_test.db-1" => backups, "backups.gone-1" => "/", "other" => "/" }.each do |key, path|
      expect(described_class.path(key)).to eq(path)
      described_class.raise!(key:, subject: "x", body: "y")
      expect(ActionMailer::Base.deliveries.last.body.to_s).to eq("y\n\nHomelab Cloud: http://example.com#{path}\n\n")
      described_class.resolve!(key:, body: "z")
      expect(ActionMailer::Base.deliveries.last.body.to_s).to include("http://example.com#{path}\n")
    end
    day = Time.utc(2026, 12, 29, 2)
    expect(described_class.day(day)).to eq("29 Dec 2026")
    create(:operator, email: "ops@example.com", time_zone: "America/New_York")
    expect(described_class.day(day)).to eq("28 Dec 2026")
  end

  it "mails when raised, again only after a day while it holds, and once when it clears" do
    freeze_time do
      expect { expect(described_class.raise!(key: "k", subject: "Something broke", body: "Details")).to be(true) }.to change { ActionMailer::Base.deliveries.size }.by(1)
      mail = ActionMailer::Base.deliveries.last
      expect(mail).to have_attributes(to: [ "ops@example.com" ], subject: "[Homelab Cloud] Something broke")
      expect(mail.body.to_s).to include("Details", "Homelab Cloud: http://example.com/")
      travel 23.hours
      expect(described_class.raise!(key: "k", subject: "Something broke", body: "Details")).to be(false)
      travel 2.hours
      expect(described_class.raise!(key: "k", subject: "Something broke", body: "Details")).to be(true)
      expect(described_class.resolve!(key: "k", body: "Fine again.")).to be(true)
      expect(ActionMailer::Base.deliveries.last.subject).to eq("[Homelab Cloud] Resolved: Something broke")
      expect(described_class.resolve!(key: "k", body: "Fine again.")).to be(false)
      expect(described_class.raise!(key: "k", subject: "Something broke", body: "Details")).to be(true) # raised again
      expect(Alert.sole).to have_attributes(first_raised_at: Time.current, resolved_at: nil)
    end
  end

  # INSTANCE-RENAME
  it "keeps a renamed instance's open alerts under its new name, and no other's" do
    keys = %w[backups.web-1 restore_test.web-1 sizes.web-1.filesystem backups.web-10 sizes.web_1.filesystem disk]
    keys.each { described_class.raise!(key: _1, subject: "#{_1.split('.')[1]}: something", body: "B") }
    described_class.raise!(key: "backups.shop-1", subject: "shop-1: old", body: "B") && described_class.resolve!(key: "backups.shop-1", body: "B")
    described_class.raise!(key: "restore_test.web-2", subject: "web-2: x", body: "B") && described_class.resolve!(key: "restore_test.web-2", body: "B")
    expect { described_class.rename!("web-1", "shop-1") }.not_to change { ActionMailer::Base.deliveries.size }
    expect(Alert.open.pluck(:key, :subject).to_h).to include("backups.shop-1" => "shop-1: something", "restore_test.shop-1" => "shop-1: something", "sizes.shop-1.filesystem" => "shop-1: something",
                                                             "backups.web-10" => "web-10: something", "sizes.web_1.filesystem" => "web_1: something")
    expect(Alert.where("key LIKE '%.web-1' OR key LIKE '%.web-1.%'")).to be_empty
  end

  it "logs only without ALERT_EMAIL" do
    ENV["ALERT_EMAIL"] = nil
    expect { expect(described_class.raise!(key: "k", subject: "S", body: "B")).to be(true) }.not_to change { ActionMailer::Base.deliveries.size }
  end

  it "logs a failed delivery, never raising, and tries again at the next check rather than a day later (R74-6)" do
    [ Net::SMTPAuthenticationError.new("535 nope"), SocketError.new("getaddrinfo") ].each do |error|
      allow(AlertMailer).to receive(:alert).and_raise(error)
      expect(Rails.logger).to receive(:error).with(%([alert] couldn't send "S2": #{error.class}))
      expect(Rails.error).to receive(:report).with(error, hash_including(handled: true, source: "alerts"))
      expect(described_class.raise!(key: "k2", subject: "S2", body: "B")).to be(false)
      expect(Alert.find_by!(key: "k2").last_sent_at).to be_nil
    end
    allow(AlertMailer).to receive(:alert).and_call_original
    expect(described_class.raise!(key: "k2", subject: "S2", body: "B")).to be(true)
  end

  describe Alerts::CheckJob do
    let(:operator) { create(:operator) }
    let(:integration) { Integration.for("cloudflare") }

    before { Integration.transaction { integration.change!(settings: { zones: "example.net" }, secret: "cf-token-#{'a' * 30}", actor: operator) } }

    def subjects = ActionMailer::Base.deliveries.map(&:subject)

    it "alerts on a failed test, an expiry close by and a credential due for rotation, and clears them" do
      run = Run.create!(job_type: "integration_check", parameters: { "integration" => "cloudflare" }, state: "failed", failure_reason: "check_failed",
                        finished_at: Time.current, **Run.starter_columns(operator))
      integration.update!(last_check_run: run)
      travel 1.second
      integration.record_check!(run:, results: [ { "ok" => false, "text" => "Can also write to x/y" } ])
      described_class.perform_now
      expect(subjects).to eq([ "[Homelab Cloud] Cloudflare: its connection test failed" ])
      expect(ActionMailer::Base.deliveries.last.body.to_s).to include("- Can also write to x/y", "http://example.com/settings/integrations/cloudflare/edit")

      integration.record_check!(run:, results: [ { "ok" => true, "text" => "fine" } ])
      integration.update!(credential_expires_at: 5.days.from_now, credential_set_at: 200.days.ago)
      described_class.perform_now
      expect(subjects.drop(1)).to contain_exactly("[Homelab Cloud] Resolved: Cloudflare: its connection test failed",
                                                  "[Homelab Cloud] Cloudflare: its credential expires #{5.days.from_now.utc.strftime("%-d %b %Y")}",
                                                  "[Homelab Cloud] Cloudflare: its credential is due for rotation")
    end

    it "alerts on a filesystem expected to fill within 30 days, and resolves it when it stops (P5-SIZES, AC-5.4)" do
      Instance.create!(tenant: "legacy/shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true)
      sample = ->(bytes, days_ago) { SizeSample.create!(tenant: "legacy/shadetree", name: "shadetree", kind: "filesystem", subject: "/", bytes:, capacity: 100_000, taken_at: days_ago.days.ago) }
      sample.(60_000, 60)
      sample.(90_000, 0)
      described_class.perform_now
      expect(subjects).to eq([ "[Homelab Cloud] shadetree: / fills by about #{20.days.from_now.utc.strftime("%-d %b %Y")}" ])
      expect(ActionMailer::Base.deliveries.last.body.to_s).to include("Grow the disk or clear space.", "tab=disks")
      sample.(50_000, 0)
      SizeSample.where(bytes: 90_000).delete_all
      described_class.perform_now
      expect(subjects.last).to start_with("[Homelab Cloud] Resolved: shadetree: / fills by about")
    end

    it "alerts only on the root filesystem, and resolves an open alert for any other on the next check (owner, 2026-12-19)" do
      Instance.create!(tenant: "legacy/shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true)
      key = "sizes.shadetree.#{Digest::SHA256.hexdigest('/var').first(16)}"
      Alerts.raise!(key:, subject: "shadetree: /var fills by about 2027-01-08", body: "Raised before only / was monitored.")
      { 60 => 60_000, 0 => 95_000 }.each do |days_ago, bytes|
        SizeSample.create!(tenant: "legacy/shadetree", name: "shadetree", kind: "filesystem", subject: "/var", bytes:, capacity: 100_000, taken_at: days_ago.days.ago)
      end
      described_class.perform_now
      expect(Alert.find_by(key:).open?).to be(false)
      expect(subjects.last).to eq("[Homelab Cloud] Resolved: shadetree: /var fills by about 2027-01-08")
      expect(Alert.open.where("key LIKE 'sizes.%'")).to be_empty
    end

    it "alerts on backups with a problem and a failed restore test, and resolves them (P5-RUNS, AC-5.3)" do
      Instance.create!(tenant: "legacy/shadetree", name: "shadetree", address: "module.shadetree", in_git: true, in_state: true)
      InstanceService.create!(tenant: "legacy/shadetree", name: "shadetree", state: "generated", services: { "backup_agent" => { "method" => "pg_dump" } }, commit_sha: "a" * 40, synced_at: Time.current)
      InstanceService.create!(tenant: "legacy/shadetree", name: "gone", state: "generated", services: { "backup_agent" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
      check = ->(kind, state, summary, problems = []) { BackupCheck.create!(tenant: "legacy/shadetree", name: "shadetree", kind:, state:, summary:, problems:, checked_at: Time.current) }
      check.("status", "problem", "1 problem (pg_dump).", [ "op-works-backup.timer isn't running: no backups are being taken." ])
      check.("restore_test", "failed", "The restore test didn't finish: 0 unreachable, 1 failed.")
      described_class.perform_now
      expect(subjects).to contain_exactly("[Homelab Cloud] shadetree: backups need attention", "[Homelab Cloud] shadetree: its restore test failed")
      expect(ActionMailer::Base.deliveries.find { _1.subject.include?("attention") }.body.to_s).to include("- op-works-backup.timer isn't running")
      travel 1.minute
      check.("status", "ok", "Backups are current (pg_dump).")
      check.("restore_test", "ok", "Restored 1 database (pg_dump).")
      described_class.perform_now
      expect(subjects.last(2)).to all(start_with("[Homelab Cloud] Resolved: shadetree:"))
    end

    it "says when a failed test left no result" do
      run = Run.create!(job_type: "integration_check", parameters: { "integration" => "cloudflare" }, state: "failed", failure_reason: "error",
                        finished_at: Time.current, **Run.starter_columns(operator))
      integration.update!(last_check_run: run)
      travel 1.second
      integration.record_check!(run:, results: [])
      described_class.perform_now
      expect(ActionMailer::Base.deliveries.last.body.to_s).to include("The test ended without a result.")
    end

    it "alerts when no image was built for more than a week, and clears once one is (P3-BUILD)" do
      old = Run.create!(job_type: "integration_check", parameters: { "integration" => "cloudflare" }, **Run.starter_columns(operator))
      old.update_columns(created_at: 60.days.ago) # a console running long before builds existed (review R93-6)
      described_class.perform_now
      expect(subjects.grep(/Images/)).to be_empty

      run = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, **Run.starter_columns(Audit::SYSTEM))
      run.update_columns(created_at: 9.days.ago)
      described_class.perform_now
      expect(subjects.last).to eq("[Homelab Cloud] Images: no Debian 13 image built since #{9.days.ago.utc.strftime("%-d %b %Y")}")
      expect(ActionMailer::Base.deliveries.last.body.to_s).to include("No build has run yet.")

      Image.create!(family: "debian13", version: "debian13-2026-w48", build_run: run, state: "failed", failure: "packer build exited with status 1")
      travel 1.day + 1.second
      described_class.perform_now
      expect(ActionMailer::Base.deliveries.last.body.to_s).to include("The last build, debian13-2026-w48, failed: packer build exited with status 1.")

      Image.create!(family: "debian13", version: "debian13-2026-w49", build_run: run, state: "built", commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_path: "/x.ova", ova_sha256: "c" * 64,
                    built_at: Time.current)
      described_class.perform_now
      expect(subjects.last).to include("Resolved: Images")
    end

    it "watches each enabled family on its own, and resolves a disabled family's alerts (ADR 0020)" do
      ubuntu_run = Run.create!(job_type: "image_build", parameters: { "image" => "ubuntu2604" }, **Run.starter_columns(Audit::SYSTEM))
      ubuntu_run.update_columns(created_at: 9.days.ago)
      debian_run = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, **Run.starter_columns(Audit::SYSTEM))
      Image.create!(family: "debian13", version: "debian13-2026-w49", build_run: debian_run, state: "built", commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_path: "/x.ova",
                    ova_sha256: "c" * 64, built_at: 1.day.ago)
      ubuntu = ImageFamilies.fetch("ubuntu2604")
      allow(ImageFamilies).to receive(:all).and_return(ImageFamilies.all.merge("ubuntu2604" => ubuntu.with(enabled: true)))
      described_class.perform_now
      expect(subjects.grep(/Images/)).to eq([ "[Homelab Cloud] Images: no Ubuntu 26.04 LTS image built since #{9.days.ago.utc.strftime("%-d %b %Y")}" ])
      expect(Alert.open.pluck(:key)).to eq([ "images.ubuntu2604.overdue" ])
      allow(ImageFamilies).to receive(:all).and_call_original
      described_class.perform_now
      expect(subjects.last).to include("Resolved: Images")
      expect(Alert.open.where("key LIKE 'images.%'")).to be_empty
    end

    it "alerts when the last build failed a gate, naming it, and clears when a later build passes (P3-GATES, AC-3.2)" do
      run = Run.create!(job_type: "image_build", parameters: { "image" => "debian13" }, **Run.starter_columns(Audit::SYSTEM))
      Image.create!(family: "debian13", version: "debian13-2026-w48", build_run: run, state: "failed", failed_gate: "disk", failure: "failed the Disk grows gate: the root filesystem is 9 GB.",
                    gates: { "boots" => "ok", "disk" => "the root filesystem is 9 GB" })
      Image.create!(family: "debian13", version: "debian13-2026-w49", build_run: run) # building: the last finished build decides
      Image.create!(family: "debian13", version: "debian13-2026-w47-2", build_run: run, state: "failed", failure: "packer build exited with status 1",
                    created_at: 1.minute.from_now) # a later build that never reached its test boot doesn't clear it (R108-8)
      described_class.perform_now
      expect(subjects.last).to eq("[Homelab Cloud] Images: debian13-2026-w48 failed the Disk grows gate")
      expect(ActionMailer::Base.deliveries.last.body.to_s).to include("failed the Disk grows gate: the root filesystem is 9 GB.", "Debian 13's default is unchanged")
      Image.find_by!(version: "debian13-2026-w49").update!(state: "built", commit_sha: "a" * 40, iso_sha256: "b" * 64, ova_path: "/x.ova", ova_sha256: "c" * 64, built_at: Time.current,
                                                          gates: Runs::ImageBuildJob::GATES.keys.index_with { "ok" }, created_at: 2.minutes.from_now)
      described_class.perform_now
      expect(subjects.last).to start_with("[Homelab Cloud] Resolved: Images")
    end
  end
end
