module Runs
  class Why
    # Looks for the cause in a failed run's log: in what the command that failed left there, and nowhere else, as a timeout that
    # was tried again and worked is no cause.
    class Finder
      # A log can be long, and what matters is at its end.
      ROWS = 3_000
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
      # Whose sign-in was refused: only of what an integration is for. A 403 from anywhere else says nothing of a sign-in.
      REFUSED = {
        "cloudflare" => [ /Authentication error \(10000\)|Invalid API Token|Unauthorized to access requested resource|cloudflare.{0,300}\b(?:HTTP status|status code) 40[13]\b/im, "Cloudflare" ],
        "vsphere" => [ /Cannot complete login due to an incorrect user name or password/i, "the ESXi host" ],
        "opnsense" => [ /opnsense.{0,300}\bstatus code:? 40[13]\b/im, "OPNsense" ],
        "state_bucket" => [ /invalid_grant|oauth2: cannot fetch token|googleapi: Error 40[13]/i, "Google" ],
        "github_app" => [ %r{Authentication failed for 'https://github\.com|could not read Username for 'https://github\.com|unable to access 'https://github\.com/[^']*': The requested URL returned error: 40[13]}i, "GitHub" ]
      }.freeze
      PATTERNS = { "unreachable" => NETWORK, "blocked" => NETWORK, "dns" => DNS, "disk" => DISK, "console_disk" => DISK, "datastore" => DATASTORE, "locked" => LOCKED, "held" => LOCKED,
                   "updating" => UPDATING, "record_taken" => RECORD, "a_record_taken" => RECORD, "name_taken" => TAKEN, "slow" => SLOW, "slow_step" => SLOW }.freeze

      # Where a long line is cut to: from the address that was asked, when it is right before.
      STARTS = %w[unreachable blocked].index_with(%r{(?:(?:Get|Head|Post|Put) "[^"]*": (?:net/http: )?)?(?:#{NETWORK.source})}i).freeze

      FATAL = /\Afatal: \[(?<host>[^\s\]]+)(?: -> (?<to>[^\]]+))?\]: /
      TASK = /\A(?:TASK|RUNNING HANDLER) \[(?:(?<role>[a-z_][a-z0-9_]*) : )?(?<task>[^\]]+)\]/
      ITEMS = /\A(?:One or more items failed|All items completed)/
      # What Ansible says of a module's failure, around the module's own words.
      AROUND = /\A(?:\[ERROR\]: )?(?:Task failed: )?(?:Module failed: |Action failed: )?/
      NO_WORDS = /\A(?:non-zero return code|MODULE FAILURE.*|Unexpected failure.*)?\z/m
      # Of a task whose result is hidden (no_log), Ansible still prints the module's message, which could hold a value. Only these are
      # ever taken from one: a path and the system's own words.
      SAFE = %r{Destination directory /[\w./-]+ does not exist|No space left on device}

      class << self
        # The tool's own words for a cause found before, cleaned, or nil.
        def quote(run, cause)
          rows = run.log_lines.where(position: cause["from"]..cause["to"]).limit(ROWS).pluck(:text)
          text = cause["tool"] == "terraform" ? plain(rows) : ansible_part(rows, cause["part"]) || rows.join(" ")
          text = text[SAFE] if cause["part"] == "safe"
          LogQuote.clean(picked(text, cause["kind"]), from: STARTS.fetch(cause["kind"], PATTERNS[cause["kind"]])) if text.present?
        end

        # Terraform's own block without its frame and wrapping: a paragraph a sentence.
        def plain(rows)
          rows.map { _1.sub(/\A[│╷╵|] ?/, "").strip }.slice_when { |one, two| one.empty? != two.empty? }.map { _1.join(" ").strip }.reject(&:empty?)
              .reject { _1.start_with?("To see which modules", "terraform providers", "with ", "on ") || _1.match?(/\A\d+: /) }
              .map { _1.sub(/\AError: /, "") }.reduce { |all, one| "#{all.delete_suffix('.').delete_suffix(':')}: #{one}" }.to_s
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

        # The line of a longer output that says it: the one with the cause, else its last.
        def picked(text, kind)
          lines = text.to_s.lines.map(&:strip).reject(&:empty?)
          (PATTERNS[kind] && lines.find { PATTERNS[kind].match?(_1) }) || lines.last
        end
      end

      def initialize(run, message)
        @run = run
        @message = message
        @tool = message[/\b([\w-]+)(?: (?:plan|clone|build))? exited with status/, 1] || "ansible-playbook"
      end

      # The cause as it is kept, or nil when the log has nothing of that command.
      def find
        rows = segment or return
        found = @tool == "terraform" ? terraform(rows) : @tool == "ansible-playbook" ? ansible(rows) : other(rows)
        found&.merge("tool" => @tool)&.compact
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
        at = rows.rindex { FATAL.match?(_1[1]) }
        return { "kind" => "reach", "problem" => problem.to_s, "instance" => instance, **lines(at ? [ rows[at] ] : []) } if problem
        return ansible_itself(rows) unless at

        task_at = rows[..at].rindex { TASK.match?(_1[1]) }
        task = rows[task_at][1].match(TASK) if task_at
        failed_task(rows, at, task_at || 0, task)
      end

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
        parts = result.slice("msg", "stderr", "module_stderr", "stdout").transform_values(&:to_s).reject { |_, text| text.blank? }
        parts.each { |part, text| known(text.last(8_000), on:, url: result["url"], step:)&.then { return _1.merge("part" => part, **step, **lines(said)) } }
        part = parts.find { |_, text| !NO_WORDS.match?(text) }&.first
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

        name = LogQuote.clean(task[:task].strip)
        { "role" => task[:role], "service" => (service_title(task[:role]) if task[:role]), "step" => (name if name && name.length <= 100 && name.exclude?(LogQuote::GONE)) }.compact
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
        at = rows.rindex { _1[1].match?(/\A(?:fatal|error|remote): |\bError\b|\berror\b/) }
        row = rows[at || -1]
        (known(row[1], on: nil) || unknown).merge(lines([ row ]))
      end

      # The cause that the text names, or nil. on: the instance the text was written on, or nil for the console.
      def known(text, on:, address: nil, url: nil, step: {})
        case text
        when LOCKED then { "kind" => (Run.where(root: run.root, state: "running").where.not(id: run.id).exists? ? "locked" : "held") }
        when UPDATING then { "kind" => "updating", "instance" => on } if on
        when DATASTORE then { "kind" => "datastore" }
        when DISK then on ? { "kind" => "disk", "instance" => on } : { "kind" => "console_disk" }
        when RECORD then record(address)
        when TAKEN then { "kind" => "name_taken", "what" => $1 } if NAME.match?($1)
        else refused(text, on) || unreached(text, on, url) || slow(text, address, step)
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

      def unreached(text, on, url)
        dns = DNS.match(text)
        found = dns || NETWORK.match(text) or return
        host = host_near(text, found, url) or return
        return { "kind" => "dns", "what" => host, "instance" => on } if dns

        blocked = on && !text.match?(/connection refused/i) && Tenant.find_by(key: run.root)&.then { !_1.legacy? && !AccessPosture.web_egress?(_1.posture) }
        { "kind" => blocked ? "blocked" : "unreachable", "what" => host, "instance" => on }
      end

      # The host the words are about: the first named after them, else the last before them, else the task's own address.
      def host_near(text, found, url)
        own = [ instance, *instance_hosts ].compact
        from = text[found.begin(0)..].scan(HOST) + text[...found.begin(0)].scan(HOST).reverse + url.to_s.scan(HOST)
        from.map(&:downcase).find { |host| own.exclude?(host) && !host.match?(/\.(?:tf|yml|yaml|json|sh|py|deb|gz|service|sock|localdomain|timeout)\z/) && !LogQuote.random?(host) }
      end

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
