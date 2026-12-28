module Runs
  # A tool's own error line, made fit to be shown outside its log (FAILURE-WHY). It comes from the log as stored, where RunLog
  # masked every secret the run was given; what is taken out here is what no run was given: a signed link, a token a tool made up,
  # a password it repeats. Where that can't be told for sure, there is no quote at all (nil), never most of one.
  module LogQuote
    MAX = 300
    LONG = 160 # from here on it starts where it says why, when it is known where
    GONE = "…".freeze

    ANSI = /\e\[[0-9;?]*[ -\/]*[@-~]/
    # Its user and password, its query and its fragment.
    LINK = %r{\b([a-z][a-z0-9+.-]*://)(?:[^\s/"'<>@]*@)?([^\s"'<>?#]*)([?#][^\s"'<>]*)?}i
    HEADER = /\b((?:proxy-)?authorization|(?:set-)?cookie|x-[a-z-]*(?:key|token|auth)[a-z-]*)\b["']?\s*[:=].*/i
    SCHEME = /\b(bearer|basic)\s+\S+/i
    # password=…, "token": "…", --secret …, API_KEY: …
    NAMED = /([\w.-]*(?:passw(?:or)?d|passphrase|pwd|secret|token|credential|api[_-]?key|private[_-]?key|access[_-]?key|(?<![a-z])key(?=["']?\s*=))[\w.-]*["']?\s*(?:=>?|:)\s*)("(?:[^"\\]|\\.)*"|'[^']*'|[^\s,;}&]+)/i
    OPTION = /(--?[\w-]*(?:passw(?:or)?d|passphrase|secret|token|key)[\w-]*)[ =]("[^"]*"|'[^']*'|\S+)/i
    # What is left when one of them is there and its value can't be told from the words around it.
    UNSURE = /-----BEGIN|\b[\w.+-]+:[^\s@\/:]+@[\w-]+\.|(?:passw(?:or)?d|passphrase|secret|token|key|credentials?)\b["']?\s+(?:is\s+|was\s+|of\s+)?["'`][^"'`]*["'`]/i
    HEX = /\b(?:\h{16,}|\h{8}-\h{4}-\h{4}-\h{4}-\h{12})\b/

    module_function

    # One line of at most MAX characters, or nil. from: where in it to start, once it is clean, when it is a LONG one.
    def clean(text, from: nil)
      line = text.to_s.scrub("").gsub(ANSI, "").gsub(/[[:cntrl:]]+/, " ").squish
      line = line.gsub(LINK) { "#{$1}#{$2}#{GONE if $3}" }
      line = line.gsub(HEADER) { "#{$1}: #{GONE}" }.gsub(SCHEME) { "#{$1} #{GONE}" }.gsub(OPTION) { "#{$1} #{GONE}" }.gsub(NAMED) { "#{$1}#{GONE}" }.gsub(HEX, GONE)
      return if UNSURE.match?(line)

      line = line.gsub(/[^\s"'`,;()<>\[\]{}|=]+/) { random?(_1) ? GONE : _1 }
      line = line[line.index(from)..] if from && line.length > LONG && line.index(from)
      line.truncate(MAX, omission: GONE, separator: " ").presence
    end

    # Whether a word looks made at random, rather than like a name, a path or a version: base64, or a long part that keeps changing
    # between letters and digits.
    def random?(word)
      return true if word.match?(%r{\A[A-Za-z0-9+/]{24,}={0,2}\z}) && !word.start_with?("/") && [ /[a-z]/, /[A-Z]/, /\d/ ].all? { word.match?(_1) }
      return true if word.start_with?("/") && word.match?(/[+=]/) && word.match?(/\d/) && word.match?(/[A-Z]/)

      word.split(%r{[-_.:/@+~]}).any? { |part| part.length >= 12 && (part.scan(/[a-zA-Z](?=\d)|\d(?=[a-zA-Z])/).size >= 3 || shuffled?(part)) }
    end

    # Letters alone, of both cases with no order to them, as a token without digits has.
    def shuffled?(part) = part.length >= 20 && part.scan(/[a-z](?=[A-Z])|[A-Z](?=[a-z])/).size > part.length / 3
  end
end
