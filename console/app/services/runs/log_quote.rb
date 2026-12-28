module Runs
  # A tool's own error line, made fit to be shown outside its log (FAILURE-WHY). It comes from the log as stored, where RunLog
  # masked every secret the run was given; this is about what no run was given: a signed link, a token a tool made up, a password it
  # repeats. A value that is named and can be taken out whole is. With anything else that speaks of a secret, or looks like one that
  # can't be taken out for sure, there is no quote at all (nil), never most of one.
  module LogQuote
    MAX = 300
    LONG = 160 # from here on it starts where it says why, when it is known where
    # A line can be long, and only what is around the cause is looked at. What is left out before it could name what is after it, so the
    # quote then starts at the cause, and BEFORE is only read.
    BEFORE = 300
    AFTER = 1_700
    GONE = "…".freeze

    ANSI = /\e\[[0-9;?]{0,20}[ -\/]{0,5}[@-~]/
    # Only where it leads: a path can be the secret itself, as a chat's hook's is.
    LINK = %r{\b([a-z][a-z0-9+.-]{0,20}://)([^\s"'<>/?#]*)([^\s"'<>]*)}i
    BARE_LINK = %r{\b((?:[a-z0-9-]{1,63}\.){1,10}[a-z]{2,24}(?::\d{1,5})?)/[^\s"'<>]+}i
    # A name with a value right after it: password=…, "token": "…". The value goes to its closing quote; without quotes it is only known
    # to be whole when it ends the line.
    WORD = /[A-Za-z0-9_.-]++/
    VALUE = /\G["']?\s{0,3}(?:=>|=|:)\s{0,3}(?:"[^"\\]*"(?!\w)|'[^'\\]*'(?!\w)|(?<=[=:])[^\s"'\\]++(?=\s*\z))/
    # What speaks of a secret, as a word of its own or a part of a name.
    ALONE = %w[pass pw pwd psk sig jwt otp auth authorization bearer basic cookie cookies session sessions sessionid signature signatures credential credentials cred creds].freeze
    WITHIN = /passw|passphrase|secret|token|credential|apikey|signature|privatekey|accesskey|authoriz/
    KEY = /\bkey["']?\s{0,3}(?:=|:)/i
    # What the log masked: [DB_PASSWORD].
    MASKED = /\[[A-Za-z0-9]+(?:[_+][A-Za-z0-9]+)+\]/
    # How known tokens start, a private key, a name and a password before a host, and a password stuck to its option.
    KNOWN = /\b(?:gh[a-z]_|github_pat_|glpat-|xox[a-z]-|[sprw]h?k[-_]|whsec_|npm_|hvs\.|AKIA|ASIA|AIza|ya29\.|eyJ|SG\.|AGE-SECRET|dop_v1_)|-----BEGIN|[^\s:@\/]:[^\s@]{1,200}@[^\s@]|(?<!\S)-p\S/
    HEX = /\b(?:\h{16,}|\h{8}-\h{4}-\h{4}-\h{4}-\h{12})\b/

    module_function

    # One line of at most MAX characters, or nil. from: where in it to start when it is a LONG one. Nothing on any error: a page never
    # breaks over a quote.
    def clean(text, from: nil)
      line = text.to_s.scrub("")
      at = (from && line.length > LONG && line.index(from)) || 0
      start = [ at - BEFORE, 0 ].max
      line = "#{line[start...at]}\0#{line[at, AFTER]}" # where the quote starts
      return if (line = safe(line)).nil?

      line.partition("\0").values_at(*(at.positive? ? [ 2 ] : [ 0, 2 ])).join.squish.truncate(MAX, omission: GONE, separator: " ").presence
    rescue StandardError
      nil
    end

    # A task's name, which its role wrote and which has no secret in it (ansible/tests/test_secrets_stay_hidden.py), or nil when it is
    # no such thing.
    def name(text)
      name = text.to_s.scrub("").gsub(ANSI, "").gsub(/[[:cntrl:]]/, " ").squish
      name if name.length.between?(1, 100) && !KNOWN.match?(name) && name.split.none? { random?(_1) }
    end

    # The line without what can be taken out, or nil when something is left that can't be told from a secret.
    def safe(line)
      line = line.gsub(ANSI, "").gsub(/[[:cntrl:]&&[^\0]]/, " ").squeeze(" ")
      return if line.scan(LINK).any? { |_, _, rest| rest.include?("@") } # a password can have a slash in it

      line = line.gsub(LINK) { "#{$1}#{$2.rpartition('@').last}#{"/#{GONE}" if $3.length > 1}" }.gsub(BARE_LINK) { "#{$1}/#{GONE}" }
      line = without_values(line).gsub(HEX, GONE)
      left = line.gsub(MASKED, "")
      return if KNOWN.match?(left) || KEY.match?(left) || speaks?(left)

      line.gsub(/[^\s"'`,;()<>\[\]{}|=\0]++/) { random?(_1) ? GONE : _1 }
    end

    # Each named value taken out, with its name.
    def without_values(line)
      out, at = +"", 0
      while (name = WORD.match(line, at))
        out << line[at...name.end(0)]
        at = name.end(0)
        next unless secret?(name[0]) || name[0].match?(/key\z/i)
        next unless (value = VALUE.match(line, at))

        out.slice!(-name[0].length..)
        out << "(#{GONE})"
        at = value.end(0)
      end
      out << line[at..]
    end

    # A word about one at the very end names no value: "an incorrect user name or password."
    def speaks?(line)
      words = line.to_enum(:scan, WORD).map { Regexp.last_match }
      words.any? { secret?(_1[0]) && line[_1.end(0)..].match?(/[^\s.!:;)"'\0]/) }
    end

    def secret?(word)
      parts = word.gsub(/([a-z0-9])([A-Z])/, '\1 \2').downcase.split(/[^a-z]+/)
      parts.any? { ALONE.include?(_1) } || WITHIN.match?(parts.join)
    end

    # Whether a word looks made at random, rather than like a name, a path or a version: base64, a part longer than words are, or one
    # that keeps changing between letters and digits.
    def random?(word)
      return true if word.match?(%r{\A[A-Za-z0-9+/]{24,}={0,2}\z}) && !word.start_with?("/") && [ /[a-z]/, /[A-Z]/, /\d/ ].all? { word.match?(_1) }
      return true if word.start_with?("/") && word.match?(/[+=]/) && word.match?(/\d/) && word.match?(/[A-Z]/)

      word.split(%r{[-_.:/@+~]}).any? { |part| part.length >= 20 || (part.length >= 12 && part.scan(/[a-zA-Z](?=\d)|\d(?=[a-zA-Z])/).size >= 3) }
    end
  end
end
