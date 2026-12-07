# Every week (config/recurring.yml): a restore test of each current instance with a backup policy (P5-RUNS, FR-5.4).
class RestoreTestsJob < BackupChecksJob
  def perform = super(restore_tests: true)
end
