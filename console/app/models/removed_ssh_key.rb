# A key that was on every instance and was taken off (SSH-KEYS), as main lists it (Generated::RemovedKeysFile). It comes off each instance
# that is known to have it, whoever put it there. One that is among main's keys again belongs there, and isn't here.
class RemovedSshKey < ApplicationRecord
  # The fingerprints of all that go: these, and those whose removal is under way.
  def self.going = pluck(:fingerprint) | SshKey.personal.where.not(removing: nil).pluck(:fingerprint) | ConsoleKeyRotation.going.keys

  # Takes main's list. now: when the plan that read it began: one that was recorded since isn't on it yet.
  def self.take!(entries, now:)
    where.not(fingerprint: entries.pluck("fingerprint")).where(created_at: ..now).delete_all
    entries.each { |entry| find_or_initialize_by(fingerprint: entry["fingerprint"]).update!(name: entry["name"], removed_on: entry["on"]) }
  end

  # The instances that are known to have it. Not one that a rotation of the console's key was finished without: the old one opens nothing.
  def on = SshKey.instances.select { _1.opened_by?(fingerprint) } - (SshKey.console_was?(fingerprint) ? ConsoleKeyRotation.left_out : [])
end
