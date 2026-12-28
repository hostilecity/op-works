module Integrations
  # A provider's own short message, for a failure's words. A client has no run's log to mask it, and what is cut in the middle of a
  # secret is masked nowhere after: so the credential the client sent is taken out first.
  module Said
    MAX = 200

    def self.short(message, *sent)
      known = sent.compact.map(&:to_s).select { _1.length >= RunLog::Masker::MIN_LENGTH }
      RunLog::Masker.new(known.each_with_index.to_h { |value, i| [ "CREDENTIAL#{i + 1 if i.positive?}", value ] }).call(message.to_s.scrub).first(MAX).presence
    end
  end
end
