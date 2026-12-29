# Settings, SSH keys (SSH-KEYS): where a key is, in words.
module SshKeysHelper
  # A row's one status, as list_status takes it: [ kind, words, detail ]. What is wrong comes before what isn't known.
  def ssh_key_status(row, changing: nil)
    all = row.instances.size
    count = "On #{row.on.size} of #{all}"
    limited = "Limited on #{few_instances(row.limited)}" if row.limited.any?
    return instance_key_status(row.instance) if row.instance

    return console_rotation_status(row, row.rotation) if row.rotation

    if changing && row.key && changing.rotates_key == row.fingerprint then changing.waiting_for_approval? ? [ :wait, "Its new key waits for your approval", nil, change_request_path(changing) ] : [ :run, "Its new key is being added", nil, change_request_path(changing) ]
    elsif row.old then rotation_status(row)
    elsif row.key&.removing then common_removal_status(row.key)
    elsif row.key&.earlier_console? then [ :warn, "The console's earlier key", "Take it off main" ]
    elsif row.key&.stranger then [ :warn, "Nobody added it here", "Until you keep it, no instance is made and no key goes on one" ]
    elsif all.zero? then [ :idle, "No instances", nil ]
    elsif row.missing.any? && row.key&.everywhere_at && (run = Run.where(job_type: "ssh_keys", root: row.missing.map(&:tenant), state: %w[queued running]).last) then [ :run, "Being added to #{few_instances(row.missing)}", count, run_path(run) ]
    elsif row.missing.any? then [ :warn, "Not on #{few_instances(row.missing)}", [ (row.missing.first.ssh_keys_note if row.missing.one? && row.key&.everywhere_at) || count, limited ].compact.join(". ") ]
    elsif row.unread.any? then [ :idle, count, [ "Not known for #{few_instances(row.unread)}", limited ].compact.join(". ") ]
    else [ :ok, all == 1 ? "On #{row.on.first.name}" : "On all #{all}", limited ]
    end
  end

  # A key that was rotated, while the old one still works (mockups keys-both.html, keys-rotating.html).
  def rotation_status(row)
    return common_removal_status(row.old, "Old key is being removed", "Removing the old key waits for your approval") if row.old.removing

    count = "New key on #{row.on.size} of #{row.instances.size}"
    if (missing = row.missing).any?
      off, on = missing.partition { _1.power_state == "off" }
      run = Run.where(job_type: "ssh_keys", root: missing.map(&:tenant), state: %w[queued running]).last
      return [ :run, count, nil, run_path(run) ] if run
      return [ :held, count, "#{few_instances(off)} #{off.one? ? 'is' : 'are'} off. It goes on when #{off.one? ? "#{off.first.name} is" : "they're"} back" ] if on.empty?

      [ :warn, count, [ "Not on #{few_instances(on)}", (on.first.ssh_keys_note if on.one?) ].compact.join(". ") ]
    elsif row.unread.any? then [ :idle, count, "Not known for #{few_instances(row.unread)}" ]
    else [ :wait, "Old and new both work", "Sign in with the new one, then remove the old" ]
    end
  end

  # The console's own, step by step (ConsoleKeyRotation; mockup keys-rotating.html). What went wrong comes first.
  def console_rotation_status(row, rotation)
    count = "New key on #{rotation.instances.count { _1.opened_by?(rotation.new_fingerprint) }} of #{rotation.instances.size}"
    case rotation.state
    when "asked"
      change = rotation.change
      change.waiting_for_approval? ? [ :wait, "Its new key waits for your approval", nil, change_request_path(change) ] : [ :run, "Its new key is being made", nil, change_request_path(change) ]
    when "putting" then console_putting_status(rotation, count)
    when "switched"
      run = rotation.backup_run
      rotation.note ? [ :warn, "Both keys work", rotation.note ] : [ :run, "Backing up the console's database", "The old key goes after that", (run_path(run) if run) ]
    else console_taking_off_status(rotation)
    end
  end

  def console_putting_status(rotation, count)
    off, on = rotation.unconfirmed.partition { _1.power_state == "off" }
    run = Run.where(job_type: "ssh_keys", root: rotation.missing.map(&:tenant), state: %w[queued running]).last || rotation.signing_in
    failed = on.select(&:ssh_keys_note)
    if run then [ :run, count, nil, run_path(run) ]
    elsif failed.any? then [ :warn, count, failed.one? ? "#{failed.first.name}: #{failed.first.ssh_keys_note}" : "It didn't work on #{few_instances(failed)}" ]
    elsif rotation.note then [ :warn, count, rotation.note ]
    elsif off.any? && on.empty? then [ :held, count, "#{few_instances(off)} #{off.one? ? 'is' : 'are'} off. It goes on when #{off.one? ? "#{off.first.name} is" : "they're"} back" ]
    else [ :run, count, nil ]
    end
  end

  # The old one after the switch, or the new one after a stop.
  def console_taking_off_status(rotation)
    words = rotation.state == "clearing" ? "Old key is being removed" : "New key is being removed"
    failed = rotation.holding.select(&:ssh_keys_note)
    change = rotation.removal_change
    if change&.waiting_for_approval? then [ :wait, words, "Taking it off main waits for your approval", change_request_path(change) ]
    elsif rotation.note then [ :warn, words, rotation.note ]
    elsif failed.any? then [ :warn, words, failed.one? ? "#{failed.first.name}: #{failed.first.ssh_keys_note}" : "It's still on #{few_instances(failed)}" ]
    else [ :run, words, nil, (change_request_path(change) if change) ]
    end
  end

  # A key that is being taken off every instance, and off main.
  def common_removal_status(key, going = "Being removed", waits = "Its removal waits for your approval")
    change = key.removal_change
    change&.waiting_for_approval? ? [ :wait, waits, nil, change_request_path(change) ] : [ :run, going, nil, (change_request_path(change) if change) ]
  end

  # One that was, on those that still have it.
  def removed_common_key_status(key)
    there = key.on
    off, on = there.partition { _1.power_state == "off" }
    if on.empty? then [ :held, "Comes off when #{few_instances(off)} #{off.one? ? 'is' : 'are'} back", nil ]
    elsif (run = Run.where(job_type: "ssh_keys", root: on.map(&:tenant), state: %w[queued running]).last) then [ :run, "Being removed from #{few_instances(on)}", nil, run_path(run) ]
    else [ :warn, "Not off #{few_instances(there)} yet", [ (on.first.ssh_keys_note if on.one?), "It still works" ].compact.join(". ") ]
    end
  end

  # The same of an instance's own deploy key (InstanceKey). In its Settings the instance isn't named again.
  def instance_key_status(instance)
    key = instance.deploy_key or return removed_key_status(instance)
    if key["stranger"] then [ :warn, "Nobody made it here", "It goes on no instance until you keep it" ]
    elsif instance.deploy_key_owed? && instance.power_state == "off" then instance.old_key_works? ? [ :held, "New key goes on when #{instance.name} is back", nil ] : [ :held, "Not on #{instance.name} yet", "It's off. It goes on once it's back" ]
    elsif instance.ssh_keys_unknown then [ instance.power_state == "off" ? :held : :warn, "Not known for #{instance.name}", instance.ssh_keys_unknown ]
    elsif !instance.deploy_key_owed? then [ :ok, "On #{instance.name}", ("Limited" if instance.ssh_keys.any? { _1["fingerprint"] == key["fingerprint"] && _1["limited"] }) ]
    elsif (run = InstanceKey.running(instance)) then [ :run, instance.old_key_works? ? "Being replaced on #{instance.name}" : "Being added to #{instance.name}", nil, run_path(run) ]
    elsif instance.old_key_works? then [ :warn, "New key isn't on #{instance.name} yet", [ instance.ssh_keys_note, "The old key still works" ].compact.join(". ") ]
    else [ :warn, "Not on #{instance.name}", instance.ssh_keys_note ]
    end
  end

  # Of one that was removed, while it isn't known to be off.
  def removed_key_status(instance)
    if instance.power_state == "off" then [ :held, "Comes off when #{instance.name} is back", nil ]
    elsif (run = InstanceKey.running(instance)) then [ :run, "Being removed from #{instance.name}", nil, run_path(run) ]
    else [ :warn, "Not off #{instance.name} yet", [ instance.ssh_keys_note, "It still works" ].compact.join(". ") ]
    end
  end

  # Who made it, or pasted it, and when.
  def deploy_key_by(key) = key["by"] && with_times("#{key['pasted'] ? 'Pasted' : 'Made'} by #{key['by']}, %s", local_time(Time.zone.parse(key["at"]), :date))

  # Whether its Settings have a line for a deploy key: nothing is deployed to a runner or a tunnel.
  def deploy_key_line?(instance)
    instance.deploy_key || instance.deploy_key_owed? || instance.deploy_key_change || (instance.in_git && instance.in_state && InstanceKey.for_services?(InstanceService.for(instance)&.services.to_h.keys))
  end

  # An instance whose keys nobody knows now: why, and when they were last read.
  def ssh_keys_unknown_status(instance) = list_status(:warn, "Not known for #{instance.name}", detail: safe_join([ instance.ssh_keys_unknown, ssh_keys_last_read(instance) ].compact, ". "))

  # An instance's own line: "3", or "3, and 1 added by hand".
  def ssh_keys_line(instance)
    extras = SshKeysPage.new.extras([ instance ])
    known = instance.ssh_keys.size - extras.size
    extras.none? ? known.to_s : "#{known}, and #{extras.size} added by hand"
  end

  # With when, where that isn't now.
  def ssh_keys_last_read(instance)
    instance.ssh_keys_read_at ? with_times("Last read %s", local_time(instance.ssh_keys_read_at)) : ("Never read" if instance.ssh_keys_unread)
  end

  private

  def few_instances(instances) = instances.size > 3 ? "#{instances.size} instances" : instances.map(&:name).to_sentence
end
