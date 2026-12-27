# JSON with an HTTP code that visitors get in maintenance, in the page's place (MAINTENANCE-JSON, FR-6.8; mockups
# maintenance-json*.html). Public, and sent as it was typed: only an answer that the tunnel's instance would take is one
# (ansible/roles/cloudflare_tunnel, tunnel_state.py, which checks it again). The page is no answer: nil.
class MaintenanceAnswer
  include ActiveModel::Model

  # Cloudflare puts its own page in place of a 502 or a 504, and has 520 to 530 for its own errors.
  REPLACED = [ 502, 504, *520..530 ].freeze
  CODES = ([ 200, *400..599 ] - REPLACED).freeze
  LIMIT = 4.kilobytes
  FIRST = { "code" => 503, "body" => %({\n  "error": "maintenance",\n  "message": "Back soon"\n}) }.freeze

  attr_reader :code, :body

  validate :code_can_be_sent, :body_is_json

  # A form sends each line's end as two characters: what was typed is one.
  def initialize(code: nil, body: nil)
    @code = code.to_s.strip
    @body = body.to_s.gsub(/\r\n?/, "\n")
    super()
  end

  # From a saved { code, body }, or nil.
  def self.load(saved) = saved && new(code: saved["code"], body: saved["body"])

  def to_h = { "code" => code.to_i, "body" => body }

  # A command that has some, without their bodies in base64, which say nothing to a reader of a run's log.
  def self.brief(text) = text.gsub(/("code":\d{3},"body":")[A-Za-z0-9+\/=]+(?=")/, '\1…')

  # What stands for it where a tunnel says what it has (tunnel_state.py, digest).
  def digest = Digest::SHA256.hexdigest("#{code.to_i}\n#{body}")

  # As a playbook is given it: nothing there reads the body as a template.
  def to_playbook = { "code" => code.to_i, "body" => Base64.strict_encode64(body) }

  private

  def code_can_be_sent
    return if code.match?(/\A\d{3}\z/) && CODES.include?(code.to_i)

    errors.add(:code, REPLACED.map(&:to_s).include?(code) ? "Cloudflare would replace this code: use 503" : "Use 200, or a code from 400 to 599")
  end

  def body_is_json
    return errors.add(:body, "Enter the JSON") if body.blank?
    return errors.add(:body, "Use at most 4 KB") if body.bytesize > LIMIT

    JSON.parse(body, allow_duplicate_key: true, max_nesting: 100)
  rescue JSON::NestingError
    errors.add(:body, "This is nested too deep")
  rescue JSON::ParserError => e
    errors.add(:body, "This isn't valid JSON: see line #{e.line || body.lines.size}")
  end
end
