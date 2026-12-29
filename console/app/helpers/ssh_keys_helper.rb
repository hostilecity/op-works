# Settings, SSH keys (SSH-KEYS): where a key is, in words.
module SshKeysHelper
  # A row's one status, as list_status takes it: [ kind, words, detail ]. What is wrong comes before what isn't known.
  def ssh_key_status(row)
    all = row.instances.size
    count = "On #{row.on.size} of #{all}"
    limited = "Limited on #{few_instances(row.limited)}" if row.limited.any?
    return instance_key_status(row.instance) if row.instance

    if row.key&.earlier_console? then [ :warn, "The console's earlier key", "Take it off main" ]
    elsif row.key&.stranger then [ :warn, "Nobody added it here", "Until you keep it, no instance is made and no key goes on one" ]
    elsif all.zero? then [ :idle, "No instances", nil ]
    elsif row.missing.any? && row.key&.everywhere_at && (run = Run.where(job_type: "ssh_keys", root: row.missing.map(&:tenant), state: %w[queued running]).last) then [ :run, "Being added to #{few_instances(row.missing)}", count, run_path(run) ]
    elsif row.missing.any? then [ :warn, "Not on #{few_instances(row.missing)}", [ (row.missing.first.ssh_keys_note if row.missing.one? && row.key&.everywhere_at) || count, limited ].compact.join(". ") ]
    elsif row.unread.any? then [ :idle, count, [ "Not known for #{few_instances(row.unread)}", limited ].compact.join(". ") ]
    else [ :ok, all == 1 ? "On #{row.on.first.name}" : "On all #{all}", limited ]
    end
  end

  # The same of an instance's own deploy key (InstanceKey). In its Settings the instance isn't named again.
  def instance_key_status(instance)
    key = instance.deploy_key
    if key["stranger"] then [ :warn, "Nobody made it here", "It goes on no instance until you keep it" ]
    elsif instance.deploy_key_owed? && instance.power_state == "off" then [ :held, "Not on #{instance.name} yet", "It's off. It goes on once it's back" ]
    elsif instance.ssh_keys_unknown then [ instance.power_state == "off" ? :held : :warn, "Not known for #{instance.name}", instance.ssh_keys_unknown ]
    elsif !instance.deploy_key_owed? then [ :ok, "On #{instance.name}", ("Limited" if instance.ssh_keys.any? { _1["fingerprint"] == key["fingerprint"] && _1["limited"] }) ]
    elsif (run = Run.where(job_type: "ssh_keys", root: instance.tenant, state: %w[queued running]).last) then [ :run, "Being added to #{instance.name}", nil, run_path(run) ]
    else [ :warn, "Not on #{instance.name}", instance.ssh_keys_note ]
    end
  end

  # Who made it, or pasted it, and when.
  def deploy_key_by(key) = key["by"] && with_times("#{key['pasted'] ? 'Pasted' : 'Made'} by #{key['by']}, %s", local_time(Time.zone.parse(key["at"]), :date))

  # Whether its Settings have a line for a deploy key: nothing is deployed to a runner or a tunnel.
  def deploy_key_line?(instance)
    instance.deploy_key || instance.deploy_key_change || (instance.in_git && instance.in_state && InstanceKey.for_services?(InstanceService.for(instance)&.services.to_h.keys))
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
