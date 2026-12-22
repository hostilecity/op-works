module Runs
  # Whether Ansible got into the instance at all, from what a playbook left in the run's log: its one problem, or nil.
  # A check that never got in says nothing about what it would change, so it is never put up for approval
  # (Runs::ServiceProposeJob), and an apply that never got in changed nothing (Runs::ServiceApplyJob).
  module Reach
    # What is wrong, by what Ansible and ssh say of it, the first that fits. "Missing sudo password" is a failed task, the
    # rest an unreachable host.
    UNREACHABLE = /\Afatal: \[[^\]]+\]: UNREACHABLE!/
    COUNTED = /\sunreachable=[1-9]/
    SUDO = /\A\s*(?:\[ERROR\]:|fatal:|failed:|"msg":).*Missing sudo password/
    SAYS = {
      sudo: /waiting for privilege escalation prompt/,
      host_key: /HOST IDENTIFICATION HAS CHANGED|Host key verification failed/i,
      sign_in: /Permission denied|Too many authentication failures/i
    }.freeze
    WORDS = {
      sign_in: "Can't sign in to %s: it doesn't have the console's SSH key. Add the public key that Settings › Integrations › Instance access shows.",
      reach: "Can't reach %s: check that it's on and that its address is right.",
      host_key: "%s's SSH host key changed. If you made it again, forget its old key first.",
      sudo: "%s asks for a password for sudo: let the console's user run sudo without one."
    }.freeze
    GUIDE = "https://github.com/hostilecity/op-works/blob/main/docs/runbooks/console-setup.md#services-phase-4".freeze

    module_function

    # From a run's lines after a position: those that can say so, in order, since a log can be long.
    def problem(run, after: 0)
      lines = run.log_lines.where(stream: %w[out err]).where("position > ?", after)
      texts = lines.where("text LIKE '%UNREACHABLE!%' OR text LIKE '%\"msg\":%' OR text LIKE '%unreachable=%' OR text LIKE '%sudo password%'").reorder(:position).pluck(:text)
      if (at = texts.index { UNREACHABLE.match?(_1) })
        said = texts[at, 2].join("\n") # its message is on the same line, or the next with "msg"
        return SAYS.find { |_, pattern| pattern.match?(said) }&.first || :reach
      end
      return :sudo if texts.any? { SUDO.match?(_1) }

      :reach if texts.any? { COUNTED.match?(_1) }
    end

    def words(problem, name) = format(WORDS.fetch(problem), name)

    # The problem words says, or nil when they are about something else.
    def said(words) = WORDS.find { |_, form| /\A#{Regexp.escape(form).sub('%s', '\S+')}/.match?(words.to_s) }&.first

    # Where to read what to do about it, or nil: an instance that is off has no guide.
    def guide(words) = (GUIDE unless [ nil, :reach ].include?(said(words)))
  end
end
