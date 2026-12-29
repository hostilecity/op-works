module Runs
  # Why a run failed, in plain words, from what its last tool left in the log (FAILURE-WHY, FR-S.1, FR-S.6). Asked only when the
  # failure has no words of its own but how the tool ended: what the console wrote itself is a sentence already.
  #
  # It is worked out once, as the run ends, and kept on the run (runs.cause) as a kind, what it names and the lines that say it.
  # No text of a tool's is kept there: its own line is read from the log when it is shown, through LogQuote.
  class Why
    # How a tool ended, as the worker writes it, and what is around that says no more.
    ENDED = /\b[\w-]+(?: (?:plan|clone|build))? exited with status \d+|\d+ unreachable, \d+ failed(?:, exit status \d+)?|(?<=: )\d+ failed\b|\bno recap\b|\AIt didn't finish on \S+\.\z/
    NOTHING_MORE = /\A(?:(?:Ansible|It|The [\w ]+|[\w' ]+) didn't (?:finish|start)(?: on \S+?| installing \S+ services)?)?[\s.:;]*\z/
    TAIL = /(?::|;)? (?:the log says why|read (?:the|its) log(?:, then try again)?)\.?/i

    # A cause's sentence and its one next step. [[…]] is a link to where it is put right, where the console has a page for that.
    SAYS = {
      "unreachable" => [ "%{who} can't reach %{what}.", "%{Again} in a few minutes." ],
      "blocked" => [ "%{who} can't reach %{what}.", "[[Check that %{tenant} allows it]], then %{again}." ],
      "absent" => [ "%{what} doesn't have what %{who} asked for.", "Check %{who_s} package sources, then %{again}." ],
      "dns" => [ "%{who} can't find %{what}.", "Check DNS, then %{again}." ],
      "disk" => [ "%{who_s} disk is full.", "[[Grow its disk]], then %{again}." ],
      "console_disk" => [ "The console's disk is full.", "Free some space on it, then %{again}." ],
      "datastore" => [ "The host has no room left on its datastore.", "Free some space on it, then %{again}." ],
      "locked" => [ "Another change to %{place} is still under way.", "%{Again} when it's done." ],
      "held" => [ "Something else is changing %{place}.", "%{Again} when it's done." ],
      "updating" => [ "%{who} is installing updates.", "%{Again} in a few minutes." ],
      "record_taken" => [ "%{what} already has a DNS record.", "Delete it in Cloudflare, then %{again}." ],
      "a_record_taken" => [ "A DNS record it needs is there already.", "Delete it in Cloudflare, then %{again}." ],
      "name_taken" => [ "%{what} already exists on the host.", "Rename or delete it there, then %{again}." ],
      "refused" => [ "%{what} refused the console's sign-in.", "[[Check it in Integrations]], then %{again}." ],
      "slow" => [ "%{what} took too long.", nil ],
      "slow_step" => [ "%{service} took too long at “%{step}”.", nil ],
      "step" => [ "%{service} stopped at “%{step}”.", nil ],
      "thing" => [ "It stopped at %{what}.", nil ],
      # Ansible couldn't get in: Runs::Reach's own sentence, which has the next step in it.
      "reach" => [ "%{reach}", nil ],
      "other" => [ "%{said}", nil ]
    }.freeze

    Step = Data.define(:before, :link, :after) do
      def to_s = [ before, link, after ].join
    end

    class << self
      # Whether a failure says only how a tool ended.
      def wordless?(message) = ENDED.match?(message.to_s)

      # What it says besides that, or nil.
      def rest(message)
        said = message.to_s.gsub(/ ?\(#{ENDED}\)/, "").gsub(/(?::|;)? ?#{ENDED}/, "").gsub(TAIL, "").sub(/\A[\s:;,.]+/, "").squish
        said unless NOTHING_MORE.match?(said)
      end

      # As a sentence of its own: a name that has a digit or a dash keeps its first letter.
      def whole(text) = text.sub(/\A[a-z']+(?=\s)/) { _1.upcase_first }.sub(/(?<![.!?])\z/, ".")

      # Works out why the run failed and keeps it. The run ends the same without it, so nothing here may stop that. log: the run's
      # own, which masks what it was given: message is the worker's, not masked yet, and nothing is kept that has a secret in it.
      def record!(run, message, log:)
        return if log.nil?

        message = log.mask(message).first(1_000)
        return unless wordless?(message)

        found = Finder.new(run, message).find(log) or return
        # What the run said, as its log has it, to tell whether its change still says the same.
        run.update_columns(cause: found.merge("message" => run.failure_said.to_s.first(1_000)))
      rescue StandardError => e
        Rails.logger.error("[runs] why run #{run.id} failed couldn't be read: #{e.class}")
        Rails.error.report(e, handled: true, source: "runs", context: { job_type: run.job_type })
      end

      def of(run) = (new(run) if run&.failed? && run.cause.is_a?(Hash) && SAYS.key?(run.cause["kind"]))
    end

    attr_reader :run

    # cause, root: for one of several things that a run did, none of which is why it failed (Runs::SeveralPlans).
    def initialize(run, cause: run.cause, root: run.root)
      @run = run
      @cause = cause
      @root = root
    end

    def kind = @cause["kind"]
    def message = @cause["message"].to_s

    # The instance that it is about, or nil: the console itself, or neither.
    def instance = @cause["instance"]

    # What an instance can't reach, for the page that can allow it: the host, and the service that needed it, if known.
    def host = (@cause["what"] if %w[unreachable blocked].include?(kind))
    def role = @cause["role"]

    # The integration whose sign-in was refused.
    def integration = @cause["integration"]

    # What the failure said besides how its tool ended, unless that is the sentence.
    def rest(message) = (self.class.rest(message)&.then { self.class.whole(_1) } unless kind == "other")

    # Where to read how to let the console in, when that is it.
    def guide = (Runs::Reach.guide(sentence) if kind == "reach")

    # An instance keeps its name as it is.
    def sentence = format(SAYS.fetch(kind).first, **words).sub(/\A(?:the|it|a) /, &:capitalize)

    # again: how the page's own way on is said: "try again", "make it again".
    def next_step(again: "try again")
      form = SAYS.fetch(kind).last or return
      before, link, after = format(form, **words, again:, Again: again.upcase_first).match(/\A(?:(.*?)\[\[(.*?)\]\])?(.*)\z/m).captures
      Step.new(before: before.to_s, link:, after:)
    end

    # Its two sentences, for a mail.
    def in_words(again: "try again") = [ sentence, next_step(again:)&.to_s ].compact.join(" ")

    # The first line of the log that says it.
    def line = @cause["from"]

    TOOLS = { "terraform" => "Terraform", "ansible-playbook" => "Ansible", "git" => "Git", "packer" => "Packer" }.freeze
    def tool = TOOLS.fetch(@cause["tool"], @cause["tool"])

    # What the tool said itself, or nil: masked in the log, and cleaned (LogQuote).
    def quote
      return @quote if defined?(@quote)

      @quote = (Finder.quote(run, @cause) if line && !hidden? && !@cause["unquoted"])
    rescue StandardError # a page never breaks over a quote
      @quote = nil
    end

    # Its output isn't shown, as it could hold a password (Ansible's no_log).
    def hidden? = @cause["hidden"] == true

    private

    def words
      who = instance || "the console"
      { who:, who_s: "#{who}'s", what: @cause["what"], tenant: Tenants::Roots.name_of(@root), place: place, service: @cause["service"] || "it", step: @cause["step"],
        said: @cause["said"] || "It stopped on an error.", reach: (Runs::Reach.words(@cause["problem"].to_sym, instance) if kind == "reach") }
    end

    def place = { Tenants::Roots::NETWORK => "the network", Tenants::Roots::HOST => "the host" }.fetch(@root) { Tenants::Roots.name_of(@root) }
  end
end
