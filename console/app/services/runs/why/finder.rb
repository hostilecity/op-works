module Runs
  class Why
    # Looks for the cause in a failed run's log: in what the command that failed left there, and nowhere else, as a timeout that
    # was tried again and worked is no cause.
    class Finder
      # A log can be long, and what matters is at its end.
      ROWS = 3_000
      # Of one error: Ruby's regular expressions are not fast on a long text without spaces.
      TEXT = 4_000
      BLOCK = 80 # lines
      # A word that is a host's name: a sentence names nothing else (LogQuote.random? leaves out a signed one).
      HOST = /(?=[a-z0-9.-]{4,253}(?![a-z0-9.-]))(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}/i
      NAME = /\A[a-z0-9][a-z0-9-]{0,62}\z/

      LOCKED = /Error acquiring the state lock/i
      UPDATING = /Could not get lock \/var\/(?:lib|cache)\/(?:dpkg|apt)|dpkg frontend lock/i
      DISK = /no space left on device|don't have enough free space|disk quota exceeded/i
      DATASTORE = /insufficient disk space on datastore/i
      RECORD = /identical record already exists|record with (?:that host|the same settings) already exists|\((?:81053|81057|81058)\)/i
      TAKEN = /The name '([^']+)' already exists/
      SLOW = /timeout (?:while )?waiting for|timed out waiting for|context deadline exceeded|async task did not complete within|command timed out/i
      DNS = /could not resolve host(?:name)?|could not resolve|temporary failure (?:in name resolution|resolving)|name or service not known|no address associated with hostname|no such host|\blookup \S+ on \S+: |server misbehaving/i
      NETWORK = %r{could ?n[o']t connect|failed to connect|unable to connect|cannot initiate the connection|dial tcp|i/o timeout|client\.timeout|tls handshake timeout|connection (?:timed out|refused|reset)|no route to host|network is unreachable|context deadline exceeded|<urlopen error|connection failure|request canceled while waiting}i
      # A mirror that apt reached and that has no such suite or package.
      ABSENT = /failed to fetch \S+(?: \S+){0,4}\s+404\b/i
      # Whose sign-in was refused: only of what an integration is for. A 403 from anywhere else says nothing of a sign-in.
      REFUSED = {
        "cloudflare" => [ /Authentication error \(10000\)|Invalid API Token|Unauthorized to access requested resource|cloudflare.{0,300}\b(?:HTTP status|status code) 40[13]\b/im, "Cloudflare" ],
        "vsphere" => [ /Cannot complete login due to an incorrect user name or password/i, "the ESXi host" ],
        "opnsense" => [ /opnsense.{0,300}\bstatus code:? 40[13]\b/im, "OPNsense" ],
        "state_bucket" => [ /invalid_grant|oauth2: cannot fetch token|googleapi: Error 40[13]/i, "Google" ],
        "github_app" => [ %r{Authentication failed for 'https://github\.com|could not read Username for 'https://github\.com|unable to access 'https://github\.com/[^']*': The requested URL returned error: 40[13]}i, "GitHub" ]
      }.freeze
      PATTERNS = { "unreachable" => NETWORK, "blocked" => NETWORK, "dns" => DNS, "absent" => ABSENT, "disk" => DISK, "console_disk" => DISK, "datastore" => DATASTORE, "locked" => LOCKED, "held" => LOCKED,
                   "updating" => UPDATING, "record_taken" => RECORD, "a_record_taken" => RECORD, "name_taken" => TAKEN, "slow" => SLOW, "slow_step" => SLOW }.freeze

      # Where a long line is cut to: from the address that was asked, when it is right before.
      STARTS = %w[unreachable blocked].index_with(%r{(?:(?:Get|Head|Post|Put) "[^"]*": (?:net/http: )?)?(?:#{NETWORK.source})}i).freeze

      FATAL = /\Afatal: \[(?<host>[^\s\]]+)(?: -> (?<to>[^\]]+))?\]: /
      TASK = /\A(?:TASK|RUNNING HANDLER) \[(?:(?<role>[a-z_][a-z0-9_]*) : )?(?<task>[^\]]+)\]/
      ITEMS = /\A(?:One or more items failed|All items completed)/
      # What Ansible says of a module's failure, around the module's own words.
      AROUND = /\A(?:\[ERROR\]: )?(?:Task failed: )?(?:Module failed: |Action failed: )?/
      NO_WORDS = /\A(?:non-zero return code|MODULE FAILURE.*|Unexpected failure.*)?\z/m
      # A line of a program that goes on after it: neither it nor what came before it is a cause. Not what only advises one to
      # ("Please try again later"), nor apt's "old ones used instead", which ends a failure.
      GOES_ON = /\bretr(?:y|ies|ying)\b|\btrying again\b|\bwill (?:re)?try\b|\battempt \d+|\bfalling back\b|\busing \S+ instead\b/i
      WARNS = /\AW: |\bwarn(?:ing)?\b/i
      # What apt and dpkg end with, whatever was wrong: the line before says it.
      SUMMARY = /unable to fetch some archives|unable to lock directory|some index files failed to download|returned an error code|errors were encountered while processing|no apport report written|killed by signal|\A\S+\.deb\z/i
      # What makes a line an error's.
      WRONG = /error|fail|denied|cannot|can't|could ?n[o']t|unable|time(?:d )?-?out|refused|no space|not enough|already|invalid|not found|no such|unreachable/i
      LAST = 5
      # The causes that name what the lines themselves do.
      FROM_TEXT = %w[unreachable blocked dns absent name_taken].freeze
      # Of a task whose result is hidden (no_log), Ansible still prints the module's message, which could hold a value. Only these are
      # ever taken from one: a path and the system's own words.
      SAFE = %r{Destination directory /[\w./-]+ does not exist|No space left on device}

      class << self
        # The tool's own words for a cause found before, cleaned, or nil.
        def quote(run, cause)
          rows = run.log_lines.where(position: cause["from"]..cause["to"]).limit(ROWS).pluck(:text)
          text = case cause["tool"]
          when "terraform" then plain(rows)
          when "ansible-playbook" then ansible_part(rows, cause["part"]) # none of a result whose own words say nothing
          else rows.join(" ")
          end
          text = text.to_s[SAFE] if cause["part"] == "safe"
          text = said(text, cause["part"]).then { |lines| lines.find { PATTERNS[cause["kind"]]&.match?(_1) } || picked(text, cause["part"]) } if %w[msg stderr module_stderr].include?(cause["part"])
          LogQuote.clean(text&.first(8_000), from: STARTS.fetch(cause["kind"], PATTERNS[cause["kind"]])) if text.present?
        end

        # Terraform's own block without its frame and wrapping: a paragraph a sentence. Its start, as it can be long.
        def plain(rows)
          rows.first(BLOCK).map { _1.first(TEXT / 4) }.map { _1.sub(/\A[│╷╵|] ?/, "").strip }.slice_when { |one, two| one.empty? != two.empty? }.map { _1.join(" ").strip }.reject(&:empty?)
              .reject { _1.start_with?("To see which modules", "terraform providers", "with ", "on ") || _1.match?(/\A\d+: /) }
              .map { _1.sub(/\AError: /, "") }.reduce { |all, one| "#{all.delete_suffix('.').delete_suffix(':')}: #{one}" }.to_s.first(TEXT)
        end

        # Ansible's result: its JSON, on one line or several, or what can still be read of one that was cut.
        def result(rows)
          json = rows.join("\n")[/\{.*/m].to_s
          JSON.parse(json[0..json.rindex("}").to_i]).then { _1.is_a?(Hash) ? _1 : {} }
        rescue JSON::ParserError
          %w[msg stderr censored].filter_map { |key| json[/"#{key}": ("(?:[^"\\]|\\.)*")/, 1]&.then { [ key, JSON.parse(_1) ] } }.to_h
        end

        def ansible_part(rows, part)
          return if part.nil?
          return rows.join(" ").sub(AROUND, "") if %w[error safe].include?(part)

          result(rows)[part].to_s
        end

        # The lines a cause may be in, the last first: of a module's own message its last, and those before it only while they are a mere
        # summary; of a program's errors the one that says how it ended.
        def said(text, part)
          return [ picked(text, part) ].compact unless part == "msg"

          lines = ended(text, BLOCK)
          lines.first((lines.index { !SUMMARY.match?(_1) } || lines.size) + 1)
        end

        # An output's last lines, the last first, back to where it last went on after something. No warnings, unless nothing else is there
        # that says what was wrong: apt warns of a mirror that it can't reach.
        def ended(text, most)
          text.to_s.lines.map(&:strip).reject(&:empty?).last(most).map { _1.first(TEXT) }.reverse.take_while { !GOES_ON.match?(_1) }.then do |lines|
            errors = lines.reject { WARNS.match?(_1) }
            errors.all? { SUMMARY.match?(_1) } ? lines : errors
          end
        end

        # The one line of an output that says how it ended: of a program's last few, the last that is an error's. An earlier one may have
        # been got over. A module's own message (msg) is about its failure in any words.
        def picked(text, part)
          part == "msg" ? said(text, part).last : ended(text, LAST).select { WRONG.match?(_1) }.then { |lines| lines.find { !SUMMARY.match?(_1) } || lines.first }
        end
      end

      def initialize(run, message)
        @run = run
        @message = message
        @tool = message[/\b([\w-]+)(?: (?:plan|clone|build))? exited with status/, 1] || "ansible-playbook"
      end

      # The cause as it is kept, or nil when the log has nothing of that command. log: the run's own (RunLog), which knows its secrets.
      def find(log)
        rows = segment or return
        found = @tool == "terraform" ? terraform(rows) : @tool == "ansible-playbook" ? ansible(rows) : other(rows)
        return unless found

        found = found.compact
        # A secret that two of the lines have between them is masked in neither: then there is no quote, and no name from them.
        split = found["from"] && log.holds_secret?(rows.filter_map { |at, text| text if at.between?(found["from"], found["to"]) }.join)
        found = found.merge("unquoted" => true) if split
        found = { "kind" => "other", "unquoted" => true, **found.slice("from", "to") } if (split && FROM_TEXT.include?(found["kind"])) || found.values.any? { log.holds_secret?(_1) }
        found.merge("tool" => @tool)
      end

      private

      attr_reader :run

      def change = (defined?(@change) ? @change : @change = run.change_request)

      def instance = (run.parameters["instance"] || change&.instance_name).presence

      # The rows, [position, text], of the last command of the tool that failed, or of its last one.
      def segment
        marks = run.log_lines.where(stream: "console").where("text LIKE '$ %' OR text LIKE 'Exited with status %'").reorder(:position).pluck(:position, :text)
        commands = marks.each_index.select { marks[_1][1].start_with?("$ #{@tool} ") }
        at = commands.reverse.find { marks[_1 + 1]&.last&.start_with?("Exited") } || commands.last or return
        from, to = marks[at][0], marks[at + 1]&.first || Float::INFINITY
        @command = marks[at][1]
        run.log_lines.where(position: (from + 1)...(to.finite? ? to : nil)).where(stream: %w[out err]).reorder(position: :desc).limit(ROWS).pluck(:position, :text).reverse.presence
      end

      # Terraform: its error blocks, the first whose cause is known, else the first.
      def terraform(rows)
        starts = rows.each_index.select { rows[_1][1].match?(/\A[│ ]*(?:Error|Warning): /) }
        blocks = starts.each_with_index.filter_map do |start, i|
          block = rows[start...(starts[i + 1] || rows.size)]
          block if block.first[1].include?("Error: ")
        end
        return if blocks.empty?

        found = blocks.lazy.filter_map { |block| known(self.class.plain(block.map(&:last)), on: nil, address: address(block))&.then { [ block, _1 ] } }.first
        block, cause = found || [ blocks.first, unknown_thing(address(blocks.first)) ]
        cause.merge("from" => block.first[0], "to" => block.last[0])
      end

      # The resource an error is about: [its module's name, its type].
      def address(block)
        text = block.map { _1[1].sub(/\A[│ ]+/, "") }.find { _1.start_with?("with ") } or return
        found = text.match(/\Awith (?:module\.([\w-]+)(?:\[[^\]]*\])?\.)?(?:[\w-]+\.)*?([a-z]+_\w+)\.[\w-]+/) or return
        [ (found[1] if NAME.match?(found[1].to_s)), found[2] ]
      end

      def unknown_thing(address) = thing(address)&.then { { "kind" => "thing", "what" => _1 } } || unknown

      def unknown = { "kind" => "other", "said" => Why.rest(@message)&.then { Why.whole(_1) } }

      def thing(address)
        name, type = address
        case type
        when "vsphere_virtual_machine" then name
        when "vsphere_virtual_disk" then "a volume"
        when "cloudflare_record" then name ? "#{name}'s DNS record" : "a DNS record"
        when /\Acloudflare_\w*tunnel/ then "the tunnel"
        when /\Acloudflare_\w*access/ then "its sign-in page"
        when /\Aopnsense_/ then "a firewall rule"
        when /\Avsphere_(?:host_)?(?:port_group|virtual_switch|distributed)/ then "the tenant's network"
        end
      end

      # Ansible: whether it got in, then the last task that failed.
      def ansible(rows)
        problem = Runs::Reach.of_playbook(@command[/--limit (\S+)/, 1], rows.map(&:last)) if instance
        at = rows.each_index.select { FATAL.match?(rows[_1][1]) }.reverse.find { !ignored?(rows, _1) }
        return { "kind" => "reach", "problem" => problem.to_s, "instance" => instance, **lines(at ? [ rows[at] ] : []) } if problem
        return ansible_itself(rows) unless at

        task_at = rows[..at].rindex { TASK.match?(_1[1]) }
        task = rows[task_at][1].match(TASK) if task_at
        failed_task(rows, at, task_at || 0, task)
      end

      # Whether the play went on after it (ignore_errors), so that it is no failure.
      def ignored?(rows, at) = rows[(at + 1)..].take_while { |_, text| !TASK.match?(text) && !FATAL.match?(text) }.any? { _1[1].strip == "...ignoring" }

      # The playbook never got to a task: an inventory it refused, or a file it couldn't read.
      def ansible_itself(rows)
        at = rows.rindex { _1[1].match?(/\A\[?ERROR/) } or return
        rows = message_rows(rows, at)
        (known(rows.map(&:last).join(" "), on: nil) || unknown).merge("part" => "error", **lines(rows))
      end

      def failed_task(rows, at, task_at, task)
        said = result_rows(rows, at)
        result = self.class.result(said.map(&:last))
        if ITEMS.match?(result["msg"].to_s) && (item = rows[task_at..at].rindex { _1[1].start_with?("failed: [") })
          said = result_rows(rows, task_at + item)
          result = self.class.result(said.map(&:last))
        end
        step = step(task)
        return hidden_task(rows[task_at..at], step).merge(step) if result.key?("censored") || said.any? { _1[1].include?('"censored"') }

        on = rows[at][1].match(FATAL)[:to].to_s.match?(/\A(?:localhost|127\.)/) ? nil : instance
        # The module's own message, or, when that says nothing, how its program's errors ended. Never what the program printed otherwise.
        part = %w[msg stderr module_stderr].find { result[_1].present? && !NO_WORDS.match?(result[_1].to_s) }
        found = self.class.said(result[part], part).lazy.filter_map { known(_1, on:, url: result["url"], step:) }.first if part
        return found.merge("part" => part, **step, **lines(said)) if found

        (step["step"] ? { "kind" => "step" } : unknown).merge("part" => part, **step, **lines(said))
      end

      # A no_log task: nothing of its result, and of its message only what SAFE has.
      def hidden_task(rows, step)
        at = rows.rindex { _1[1].start_with?("[ERROR]: ") }
        said = at ? message_rows(rows, at) : []
        safe = said.map(&:last).join(" ")[SAFE]
        kind = if safe && DISK.match?(safe) then instance ? "disk" : "console_disk" else step["step"] ? "step" : "other" end
        { "kind" => kind, "instance" => (instance if kind == "disk"), "said" => (unknown["said"] if kind == "other"), **(safe ? { "part" => "safe" } : { "hidden" => true }), **lines(said.presence || [ rows.last ]) }
      end

      # The step, as its page names it: the service by its title, and the task by its name.
      def step(task)
        return {} unless task

        { "role" => task[:role], "service" => (service_title(task[:role]) if task[:role]), "step" => LogQuote.name(task[:task]) }.compact
      end

      def service_title(role)
        catalog = StoredCatalog.catalog
        catalog&.fetch(role)&.title
      rescue ServiceCatalog::Invalid, KeyError
        nil
      end

      # A result's rows: one, or up to the brace that closes it.
      def result_rows(rows, at)
        return [ rows[at] ] unless rows[at][1].end_with?("{")

        last = rows[at..].index { _1[1] == "}" }
        rows[at..(last ? at + last : at)]
      end

      # A message's rows: up to where Ansible says where the task is.
      def message_rows(rows, at)
        last = rows[(at + 1)..].index { |_, text| text.strip.empty? || text.match?(/\A(?:Origin: |fatal: |failed: |TASK |\[)/) }
        rows[at..(last ? at + last : rows.size - 1)].first(20)
      end

      def lines(rows) = rows.any? ? { "from" => rows.first[0], "to" => rows.last[0] } : {}

      # Any other tool: its last line that calls itself an error.
      def other(rows)
        at = rows.rindex { _1[1].match?(/\A(?:fatal|error|remote): |\bError\b|\berror\b|\berrored after\b/) }
        row = rows[at || -1]
        (known(row[1], on: nil) || unknown).merge(lines([ row ]))
      end

      # The cause that the text names, or nil. on: the instance the text was written on, or nil for the console.
      def known(text, on:, address: nil, url: nil, step: {})
        text = text.first(TEXT)
        case text
        when LOCKED then { "kind" => (Run.where(root: run.root, state: "running").where.not(id: run.id).exists? ? "locked" : "held") }
        when UPDATING then { "kind" => "updating", "instance" => on } if on
        when DATASTORE then { "kind" => "datastore" }
        when DISK then on ? { "kind" => "disk", "instance" => on } : { "kind" => "console_disk" }
        when RECORD then record(address)
        when TAKEN then { "kind" => "name_taken", "what" => $1 } if NAME.match?($1)
        else refused(text, on) || absent(text, on) || unreached(text, on, url) || slow(text, address, step)
        end
      end

      def record(address)
        file = change&.files.to_a.filter_map { _1["write"] }.find { address && _1["name"] == address.first }
        name = [ file["dns_name"], file["dns_zone"] ].compact_blank.join(".") if file
        name.to_s.match?(/\A#{HOST}\z/o) ? { "kind" => "record_taken", "what" => name } : { "kind" => "a_record_taken" }
      end

      # Only the console signs in with an integration's credential, so nothing an instance says is one's refusal.
      def refused(text, on)
        return if on

        key, (_, label) = REFUSED.find { |_, (pattern, _)| pattern.match?(text) }
        key = "vsphere_network" if key == "vsphere" && run.root == Tenants::Roots::HOST
        { "kind" => "refused", "integration" => key, "what" => label } if key
      end

      def absent(text, on)
        text = bare(text)
        found = ABSENT.match(text) or return
        hosts(found[0]).first&.then { { "kind" => "absent", "what" => _1.downcase, "instance" => on } }
      end

      def unreached(text, on, url)
        text = bare(text)
        dns = DNS.match(text)
        found = dns || NETWORK.match(text) or return
        host = host_near(text, found, url) or return
        return { "kind" => "dns", "what" => host, "instance" => on } if dns

        blocked = on && !text.match?(/connection refused/i) && Tenant.find_by(key: run.root)&.then { |tenant| !tenant.legacy? && !AccessPosture.web_egress?((Instance.current.find_by(tenant: tenant.key, name: on)&.then { tenant.rail_of(_1) } || tenant.rail).posture) }
        { "kind" => blocked ? "blocked" : "unreachable", "what" => host, "instance" => on }
      end

      # The text with each link cut to its host: what a link asks for is no host that was asked.
      def bare(text) = text.gsub(LogQuote::LINK) { "#{$1}#{$2.rpartition('@').last}" }.gsub(LogQuote::BARE_LINK) { $1 }

      # A link that was being fetched when it failed, and one that is only advice.
      FETCHED = /\b(?:fetch|get|head|post|put|access|request|download|downloading|open|from|pull|pulling|to)\s+["']?\z/i
      ADVICE = %r{\b(?:see|visit|read|at|help)\b:?\s+["'(]?[a-z][a-z0-9+.-]{0,20}://[^\s"'<>]+}i

      # The host the words are about: the link's that was being fetched, as that is what was asked for, wherever it led; else the first named
      # after them, else the last before them, else the task's own address.
      def host_near(text, found, url)
        own = [ instance, *instance_hosts ].compact
        before, after = text[...found.begin(0)], text[found.begin(0)..]
        before = before.gsub(ADVICE, " ")
        link = before.to_enum(:scan, LogQuote::LINK).map { Regexp.last_match }.last
        asked = link && FETCHED.match?(link.pre_match) ? hosts(link[2]) : []
        from = asked + hosts(after) + hosts(before).reverse + hosts(bare(url.to_s))
        from.map(&:downcase).find { |host| own.exclude?(host) && !host.match?(/\.(?:tf|yml|yaml|json|sh|py|deb|gz|service|sock|localdomain|timeout)\z/) && !LogQuote.random?(host) }
      end

      # The names in a text that are a host's, word by word.
      def hosts(text) = text.scan(/[a-z0-9.-]++/i).filter_map { |word| word.delete_suffix(".").then { _1 if _1.length <= 253 && _1.match?(/\A#{HOST}\z/o) } }

      def instance_hosts = [ @command.to_s[/--limit (\S+)/, 1]&.downcase ]

      def slow(text, address, step)
        waits = SLOW.match?(text) || (step["step"].to_s.start_with?("Wait") && text.match?(/time[d ]?out/i))
        return unless waits
        return { "kind" => "slow_step" } if step["step"]

        { "kind" => "slow", "what" => thing(address) || "It" }
      end
    end
  end
end
