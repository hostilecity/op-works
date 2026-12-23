# Hides what looks like a secret in a container's log lines (SERVICE-TABS-DOCKER), after the instance hid the container's
# own and the worker the console's: by shape, so it knows none of them. What has no such shape stays: a short password in
# a sentence, one split over lines, and every email, address and name. No page may say a log is safe to share.
module LogRedaction
  HIDDEN = "[hidden]".freeze
  # A secret's name up to its value: "name"=>, name:, name= and the same with escaped quotes. A header's value goes to its
  # end, a cookie's having spaces.
  NAMED = /(?:passw(?:or)?d|passphrase|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|credential|csrf|otp|signature|(?<header>authorization|cookie|x-api-key|cf-access-))[\w.-]{0,64}\\{0,4}["']?\s{0,4}(?:=>|=|:)\s{0,4}/i
  OPENS = /\G(?:\\{0,4}["'])/
  BARE_ENDS = /[\s"',;&\\)}\]]/
  SCHEMED = /\G(?:bearer|basic|digest)\b/i
  SCHEME = %r{\b(bearer|basic|digest)\s{1,4}[A-Za-z0-9._~+/=-]{6,}}i
  USERINFO = %r{://[^\s/@"']{1,2000}@}
  JWT = /\beyJ[\w-]{1,4000}\.[\w.-]+/
  RANDOM = %r{[A-Za-z0-9+/_=-]{32,}}
  UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
  KEY_BEGINS = /-----BEGIN [A-Z ]*PRIVATE KEY-----/
  KEY_ENDS = /-----END [A-Z ]*PRIVATE KEY-----/
  KEY_LINE = %r{\A\s*[A-Za-z0-9+/=]+\s*\z}

  module_function

  # Lines in, as many out. A private key goes with every line of it, its last when it began before the first line too.
  def lines(texts)
    keys = key_lines(texts)
    texts.each_with_index.map { |text, index| keys.include?(index) ? HIDDEN : line(text) }
  end

  def line(text)
    named(text)
      .gsub(SCHEME) { "#{Regexp.last_match(1)} #{HIDDEN}" }
      .gsub(USERINFO, "://#{HIDDEN}@")
      .gsub(JWT, HIDDEN)
      .gsub(RANDOM) { UUID.match?(_1) ? _1 : HIDDEN }
  end

  # Every named value. Scanned by hand: the closing quote is the same as the opening one, and a pattern that says so can
  # crash Ruby's engine (seen on 3.3.6).
  def named(text)
    out = +""
    at = 0
    while (found = NAMED.match(text, at))
      from = found.end(0)
      open = text.match(OPENS, from)&.to_s.to_s
      start = from + open.length
      stop = value_end(text, start, open, header: found[:header])
      scheme = text.match(SCHEMED, start)&.to_s if found[:header]
      out << text[at...start]
      out << (scheme ? "#{scheme} #{HIDDEN}" : HIDDEN) if stop > start
      at = stop
    end
    out << text[at..].to_s
  end

  def value_end(text, start, open, header:)
    return header ? text.length : (text.index(BARE_ENDS, start) || text.length) if open.empty?

    at = start
    while (close = text.index(open, at))
      return close unless close > start && text[close - 1] == "\\"

      at = close + 1
    end
    text.length # never closed
  end

  def key_lines(texts)
    found = Set.new
    inside = false
    texts.each_with_index do |text, index|
      inside ||= KEY_BEGINS.match?(text)
      if KEY_ENDS.match?(text)
        (index - 1).downto(0) { |before| KEY_LINE.match?(texts[before]) ? found << before : break } unless inside
        inside = false
        found << index
      elsif inside then found << index
      end
    end
    found
  end

  private_class_method :named, :value_end, :key_lines
end
