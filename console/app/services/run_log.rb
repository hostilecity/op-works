# A run's log (FR-S.1): every line is masked, kept in the database and streamed to open pages (Turbo Streams over Action
# Cable). No secret value is ever stored or sent: each one the worker injects is replaced by its name before a line
# leaves this class.
class RunLog
  MAX_LINE = 4_000 # a longer line is cut, so one runaway line can't fill the database
  # A play's report to the worker is one line of JSON, as long as what it is about (every container, every table): in a run that reads
  # reports it is kept whole up to here, as a cut one can't be read. All of a run's together have a limit too, and past it a report is
  # cut as any line is, so nothing that prints such lines can fill the database either.
  MAX_REPORT = 256_000
  MAX_REPORTS = 1_024_000
  # As Ansible prints a debug task's message, on a line of its own. What a program printed is never that: Ansible escapes its quotes.
  REPORT = /\A\s+"msg": "OP_WORKS_[A-Z_]+ /
  MAX_LINES = 50_000 # per run; past it, lines are dropped with one note (review R71-12)

  # reports: whether the run reads its plays' reports back from here (Runs::AnsibleWork#play_messages).
  def initialize(run, secrets: {}, reports: false)
    @run = run
    @reports_room = reports ? MAX_REPORTS : 0
    @masker = Masker.new(secrets)
    @position = run.log_lines.maximum(:position) || 0
  end

  # Output from a command, a batch of lines at a time: one insert and one broadcast per batch.
  def out_lines(lines) = write(lines, "out")

  def out(text) = write(text.to_s.split(/\r?\n/, -1).presence || [ "" ], "out")

  # The worker's own notes: what it runs, how it ended.
  def console(text) = write(text.to_s.split(/\r?\n/, -1).presence || [ "" ], "console")

  # Whether a line was too long to be kept whole.
  def self.cut?(text) = [ MAX_LINE, MAX_REPORT ].include?(text.length)

  # Once the run has read its reports and succeeded, they are cut as other lines are: an hourly read's would only pile up.
  def cut_reports
    return unless @reported

    RunLogLine.where(run_id: @run.id).where("length(text) > ?", MAX_LINE).update_all([ "text = left(text, ?) || '…'", MAX_LINE ])
  rescue ActiveRecord::ActiveRecordError => e
    Rails.logger.warn("[runs] run #{@run.id}'s reports couldn't be cut: #{e.class}")
  end

  # A secret learnt while the run goes on (a token a test obtains): masked in everything written from now on.
  def add_secret(name, value) = @masker.add(name, value)

  # The text as it would be written: every secret masked. For anything shown elsewhere (a connection test's results).
  def mask(text) = @masker.call(text.to_s)

  # Whether a secret the run was given is in the text whatever is between its characters: a tool that wraps its lines leaves one in
  # two of them, which the lines' own masking can't see and which joining them would put together again (FAILURE-WHY).
  def holds_secret?(text) = @masker.within?(text.to_s)

  # Replaces every secret value with [NAME], and the forms tools print them in: URL-encoded, base64 and JSON-escaped
  # (review R71-5): as Rails escapes it, with < > & as \u003c and so on, as most tools do, with those as they are, and as
  # Python does (Ansible), with nothing but ASCII. Matches are found in every form first and overlapping ones are masked together, so two secrets that
  # share characters leave nothing between them. A multi-line value is masked line by line, since output is read by
  # line. A value too short to mask safely is refused: it would hide ordinary words, or leak.
  class Masker
    MIN_LENGTH = 6

    def initialize(secrets)
      @pieces = []
      secrets.each { |name, value| add(name, value) }
    end

    def add(name, value)
      lines = value.to_s.split(/\r?\n/).reject(&:empty?)
      raise ArgumentError, "the secret #{name} is shorter than #{MIN_LENGTH} characters, too short to mask" if lines.any? { _1.length < MIN_LENGTH }

      @pieces |= lines.flat_map { |piece| forms(piece).map { [ _1, name.to_s ] } }
      self
    end

    # The length of the longest form it looks for.
    def longest = @pieces.map { |piece, _| piece.length }.max.to_i

    # Spaces, line breaks and the frame that Terraform draws.
    BETWEEN = /[\s│╷╵|]+/
    def within?(text)
      joined = text.gsub(BETWEEN, "")
      @pieces.any? { |piece, _| (bare = piece.gsub(BETWEEN, "")).present? && joined.include?(bare) }
    end

    def call(text)
      return text if @pieces.empty?

      ranges = @pieces.flat_map { |piece, name| occurrences(text, piece).map { [ _1, _1 + piece.length, name ] } }
      return text if ranges.empty?

      merge(ranges).reverse_each.reduce(text.dup) { |masked, (from, to, names)| masked[from...to] = "[#{names.join('+')}]"; masked }
    end

    private

    def forms(piece)
      [ piece, CGI.escape(piece), ERB::Util.url_encode(piece), Base64.strict_encode64(piece), Base64.urlsafe_encode64(piece, padding: false),
        piece.to_json[1...-1], JSON.generate(piece)[1...-1], JSON.generate(piece, ascii_only: true)[1...-1] ].select { _1.length >= MIN_LENGTH }.uniq
    end

    def occurrences(text, piece)
      found = []
      at = 0
      while (index = text.index(piece, at))
        found << index
        at = index + 1
      end
      found
    end

    # Overlapping or touching ranges become one, naming every secret in it.
    def merge(ranges)
      ranges.sort_by(&:first).each_with_object([]) do |(from, to, name), merged|
        if merged.any? && from <= merged.last[1]
          merged.last[1] = [ merged.last[1], to ].max
          merged.last[2] |= [ name ]
        else
          merged << [ from, to, [ name ] ]
        end
      end
    end
  end

  private

  def write(lines, stream)
    return if lines.empty? || @cut

    room = MAX_LINES - @position
    if lines.size > room
      lines = lines.first([ room, 0 ].max)
      @cut = true
    end
    rows = lines.map { |raw| { run_id: @run.id, position: @position += 1, stream:, text: kept(@masker.call(raw.to_s.scrub), stream) } }
    rows << { run_id: @run.id, position: @position += 1, stream: "console", text: "The log was cut at #{MAX_LINES} lines; later lines were not kept." } if @cut
    insert(rows)
  end

  # What is kept of a line, once it is masked.
  def kept(text, stream)
    return text.first(MAX_LINE) unless text.length > MAX_LINE && stream == "out" && REPORT.match?(text)

    whole = text.first(MAX_REPORT)
    return text.first(MAX_LINE) if whole.length > @reports_room

    @reported = true
    @reports_room -= whole.length
    whole
  end

  def insert(rows, retried: false)
    # In a savepoint, so a collision inside a caller's transaction (recovery's) can be retried.
    RunLogLine.transaction(requires_new: true) { RunLogLine.insert_all!(rows) }
    created = RunLogLine.where(run_id: @run.id, position: rows.first[:position]..rows.last[:position]).order(:position).to_a
    Turbo::StreamsChannel.broadcast_append_to(@run, :log, targets: "#run_#{@run.id}_log, .run_#{@run.id}_log", partial: "runs/log_lines", locals: { lines: created })
  rescue ActiveRecord::RecordNotUnique
    raise if retried

    # Another writer added lines (recovery noting an interruption): continue after them.
    @position = @run.log_lines.maximum(:position) || 0
    insert(rows.map { _1.merge(position: @position += 1) }, retried: true)
  end
end
