# Settings, SSH keys (SSH-KEYS): where a key is, in words.
module SshKeysHelper
  # A row's one status, as list_status takes it: [ kind, words, detail ]. What is wrong comes before what isn't known.
  def ssh_key_status(row)
    all = row.instances.size
    count = "On #{row.on.size} of #{all}"
    if row.elsewhere.any? then [ :warn, "Also on #{few_instances(row.elsewhere)}", "Not #{row.name}'s" ]
    elsif all.zero? then [ :idle, "No instances", nil ]
    elsif row.missing.any? then [ :warn, "Not on #{few_instances(row.missing)}", count ]
    elsif row.unread.any? then [ :idle, count, ssh_keys_unread(row.unread) ]
    else [ :ok, all == 1 ? "On #{row.on.first.name}" : "On all #{all}", nil ]
    end
  end

  # An instance's own line: "3", or "3, and 1 added by hand", or "3, and 1 more" for one that is another tenant's.
  def ssh_keys_line(instance)
    extras = SshKeysPage.new.extras([ instance ])
    known = instance.ssh_keys.size - extras.size
    extras.none? ? known.to_s : "#{known}, and #{extras.size} #{extras.any?(&:tenant) ? "more" : "added by hand"}"
  end

  private

  def ssh_keys_unread(instances)
    name, why = instances.first.name, instances.first.ssh_keys_unread
    return "Not known for #{few_instances(instances)}" unless instances.one? && why

    why.include?(name) ? why : "#{name}: #{why.downcase_first}"
  end

  def few_instances(instances) = instances.size > 3 ? "#{instances.size} instances" : instances.map(&:name).to_sentence
end
