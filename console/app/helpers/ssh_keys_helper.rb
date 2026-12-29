# Settings, SSH keys (SSH-KEYS): where a key is, in words.
module SshKeysHelper
  # A row's one status, as list_status takes it: [ kind, words, detail ]. What is wrong comes before what isn't known.
  def ssh_key_status(row)
    all = row.instances.size
    count = "On #{row.on.size} of #{all}"
    limited = "Limited on #{few_instances(row.limited)}" if row.limited.any?
    if row.removing then row.removing == :going ? [ :run, "Being removed", nil ] : [ :wait, "Its removal waits for you", nil ]
    elsif row.elsewhere.any? then [ :warn, "Also on #{few_instances(row.elsewhere)}", "Not #{row.name}'s" ]
    elsif row.key&.stranger then [ :warn, "Nobody added it here", "No key goes on an instance until you keep it" ]
    elsif all.zero? then [ :idle, "No instances", nil ]
    elsif row.missing.any? && row.key&.everywhere_at && (run = Run.where(job_type: "ssh_keys", root: row.missing.map(&:tenant), state: %w[queued running]).last) then [ :run, "Being added to #{few_instances(row.missing)}", count, run_path(run) ]
    elsif row.missing.any? then [ :warn, "Not on #{few_instances(row.missing)}", [ (row.missing.first.ssh_keys_note if row.missing.one? && row.key&.everywhere_at) || count, limited ].compact.join(". ") ]
    elsif row.unread.any? then [ :idle, count, [ "Not known for #{few_instances(row.unread)}", limited ].compact.join(". ") ]
    else [ :ok, all == 1 ? "On #{row.on.first.name}" : "On all #{all}", limited ]
    end
  end

  # A removed key that an instance still has: why.
  def ssh_key_left_status(removal)
    off = removal.instance.power_state == "off"
    list_status(off ? :off : :warn, "#{removal.key_name} is still on #{removal.instance.name}", detail: off ? "It's off. The key goes once it's back" : removal.note)
  end

  # An instance whose keys nobody knows now: why, and when they were last read.
  def ssh_keys_unknown_status(instance) = list_status(:warn, "Not known for #{instance.name}", detail: safe_join([ instance.ssh_keys_unknown, ssh_keys_last_read(instance) ].compact, ". "))

  # An instance's own line: "3", or "3, and 1 added by hand", or "3, and 1 more" for one that is another tenant's.
  def ssh_keys_line(instance)
    extras = SshKeysPage.new.extras([ instance ])
    known = instance.ssh_keys.size - extras.size
    extras.none? ? known.to_s : "#{known}, and #{extras.size} #{extras.any?(&:tenant) ? "more" : "added by hand"}"
  end

  # With when, where that isn't now.
  def ssh_keys_last_read(instance)
    instance.ssh_keys_read_at ? with_times("Last read %s", local_time(instance.ssh_keys_read_at)) : ("Never read" if instance.ssh_keys_unread)
  end

  private

  def few_instances(instances) = instances.size > 3 ? "#{instances.size} instances" : instances.map(&:name).to_sentence
end
