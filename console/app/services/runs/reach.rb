module Runs
  # Whether Ansible got into the instance at all, from what its playbooks left in the run's log: the one problem, or nil.
  # A check that never got in says nothing about what it would change, so it is never put up for approval
  # (Runs::ServiceProposeJob), and an apply that never got in changed nothing (Runs::ServiceApplyJob).
  #
  # Only Ansible's own lines about the host the playbook was limited to count: its recap, then its last fatal line. What a
  # task printed is JSON inside such a line, its quotes escaped, so it never reads as one of them.
  module Reach
    COMMAND = /\A\$ (?:ansible-playbook .*--limit (?<host>\S+))?/
    RECAP = /\A(?<host>\S+)\s+:\s+ok=\d+\s+changed=\d+\s+unreachable=(?<unreachable>\d+)\s+failed=(?<failed>\d+)/
    # The lines those are found among, since a log can be long.
    LINES = "(stream = 'console' AND text LIKE '$ %') OR (stream IN ('out', 'err') AND (text LIKE 'fatal: %' OR text LIKE '%\"msg\": \"%' OR text LIKE '% unreachable=%'))".freeze
    # "Missing sudo password" is a failed task's own message, the rest an unreachable host's: ssh's words, or the first
    # thing Ansible does there, making its folder.
    SUDO = /"msg": "(?:Task failed: )?Missing sudo password/
    # wait_for_connection gives up as a failed task, not an unreachable host, with ssh's last words in its message.
    WAITED = /"msg": "(?:Task failed: )?(?:Action failed: )?timed out waiting for ping module test/
    SAYS = {
      dns: /Could not resolve hostname/i,
      sudo: /waiting for privilege escalation prompt/,
      disk: /No space left on device/,
      no_host_key: /host key is known for .* and you have requested strict checking/i,
      host_key: /HOST IDENTIFICATION HAS CHANGED|Host key verification failed/i,
      sign_in: /Permission denied \(|Permission denied, please try again|Too many authentication failures/i
    }.freeze
    WORDS = {
      sign_in: "Can't sign in to %s: it doesn't have the console's SSH key, or has an earlier one. Add the key that Settings › Integrations › Instance access shows.",
      dns: "%s's name can't be found in DNS. Check that Cloudflare has its record, and that your DNS server allows private addresses in its zone, then try again. " \
           "A new record can take half an hour to show.",
      reach: "Can't reach %s: check that it's on and that its address is right.",
      host_key: "%s's SSH host key changed. If you made it again, forget its old key first.",
      no_host_key: "%s was renamed, but its SSH host key isn't pinned under its new name, and the console takes no new one after a rename. Pin it by hand.",
      sudo: "%s asks for a password for sudo: let the console's user run sudo without one.",
      disk: "%s's disk is full: free some space on it."
    }.freeze
    # The problems the runbook's section is about.
    GUIDED = %i[sign_in host_key no_host_key sudo].freeze
    GUIDE = "https://github.com/hostilecity/op-works/blob/main/docs/runbooks/console-setup.md#services-phase-4".freeze

    module_function

    # The first problem of the playbooks in a run's log after a position.
    def problem(run, after: 0)
      texts = run.log_lines.where("position > ?", after).where(LINES).reorder(:position).pluck(:text)
      texts.slice_before { COMMAND.match?(_1) }.lazy.filter_map { |command, *lines| of_playbook(COMMAND.match(command)&.[](:host), lines) }.first
    end

    # One playbook's, limited to host.
    def of_playbook(host, lines)
      return nil unless host

      recap = lines.filter_map { RECAP.match(_1) }.reverse.find { _1[:host] == host }
      return nil if recap && recap[:unreachable] == "0" && recap[:failed] == "0"

      last = lines.rindex { _1.start_with?("fatal: [#{host}]: ") }
      said = last ? lines[last, lines[last].include?('"msg": "') ? 1 : 2].join("\n") : "" # its message, or the next line's
      if said.start_with?("fatal: [#{host}]: UNREACHABLE!") || WAITED.match?(said) then SAYS.find { |_, pattern| pattern.match?(said) }&.first || :reach
      elsif SUDO.match?(said) then :sudo
      elsif recap && recap[:unreachable] != "0" then :reach
      end
    end

    def words(problem, name) = format(WORDS.fetch(problem), name)

    # The problem words says, or nil when they are about something else.
    def said(words) = WORDS.find { |_, form| /\A#{Regexp.escape(form).sub('%s', '\S+')}/.match?(words.to_s) }&.first

    # Where to read what to do about it, or nil.
    def guide(words) = (GUIDE if GUIDED.include?(said(words)))
  end
end
