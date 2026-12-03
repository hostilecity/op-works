# A run's log (FR-S.1): every line is masked, kept in the database and streamed to open pages (Turbo Streams over Action
# Cable). No secret value is ever stored or sent: each one the worker injects is replaced by its name before the line
# leaves this class.
class RunLog
  MAX_LINE = 4_000 # a longer line is cut, so one runaway line can't fill the database

  def initialize(run, secrets: {})
    @run = run
    @masker = Masker.new(secrets)
    @position = run.log_lines.maximum(:position) || 0
  end

  # Output from a command.
  def out(text) = write(text, "out")

  # The worker's own notes: what it runs, how it ended.
  def console(text) = write(text, "console")

  # Replaces every secret value with [NAME]. A multi-line secret is masked line by line, since output is read by line.
  class Masker
    MIN_LENGTH = 4 # shorter values would mask ordinary words; secrets this short are refused where they are set

    def initialize(secrets)
      pieces = secrets.flat_map { |name, value| value.to_s.split(/\r?\n/).map { |piece| [ piece, name ] } }
      # Longest first, so a secret that contains another is masked whole.
      @pieces = pieces.select { |piece, _| piece.length >= MIN_LENGTH }.uniq.sort_by { |piece, _| -piece.length }
    end

    def call(text) = @pieces.reduce(text) { |masked, (piece, name)| masked.gsub(piece) { "[#{name}]" } }
  end

  private

  def write(text, stream)
    text.to_s.scrub.split(/\r?\n/, -1).then { |lines| lines.empty? ? [ "" ] : lines }.each do |raw|
      line = @run.log_lines.create!(position: @position += 1, stream:, text: @masker.call(raw).first(MAX_LINE))
      Turbo::StreamsChannel.broadcast_append_to(@run, :log, target: "run_#{@run.id}_log", partial: "runs/log_line", locals: { line: })
    end
  end
end
