module Integrations
  module Checks
    # The Terraform state bucket with a service account key (NFR-1): it lists state under each of its prefixes and is
    # refused a listing outside them all (TENANT-CREATE): projects/ for legacy tenants' and the system roots' state
    # (projects/<name>), tenants/ for new tenants' (tenants/<name>). Under each it also writes a small probe object and
    # deletes it again (<prefix>_console-check/probe-<random>, a name no root's state can have), so a tenant's first apply
    # can't be the first thing to find the account can't write tenants/ (review of #246). The key signs a short-lived
    # token request; it, the token and these requests stay on the worker, which runs the check.
    class StateBucket < Check
      LEGACY_PREFIX = "projects/".freeze
      TENANTS_PREFIX = "tenants/".freeze
      # Where no prefix lists: the bucket's top, outside both. A listing here must be refused.
      OUTSIDE = "".freeze
      TOKEN_URI = "https://oauth2.googleapis.com/token".freeze
      SCOPE = "https://www.googleapis.com/auth/devstorage.read_write".freeze
      API = "https://storage.googleapis.com/storage/v1".freeze
      UPLOAD = "https://storage.googleapis.com/upload/storage/v1".freeze
      PROBE = "_console-check/probe-".freeze

      # The key file has short lines the log can't mask on their own; its key id and the private key's lines can be.
      def self.secrets(credential, name)
        key = JSON.parse(credential)
        lines = key["private_key"].to_s.lines.map(&:strip).select { _1.length >= RunLog::Masker::MIN_LENGTH }
        { "#{name}_id" => key["private_key_id"].to_s, name => lines.join("\n") }.select { _2.length >= RunLog::Masker::MIN_LENGTH }
      end

      # The prefixes the settings list: prefixes, or the one prefix saved before TENANT-CREATE.
      def self.prefixes(settings) = Array(settings["prefixes"].presence || settings["prefix"].presence)

      private

      def checks
        key = JSON.parse(@credential)
        stop("The key's token address isn't Google's: refusing to sign a request for it") unless key["token_uri"].in?([ nil, TOKEN_URI ])

        token = access_token(key)
        passed("Signed in as #{key['client_email']}")
        bucket = @settings["bucket"]
        prefixes = self.class.prefixes(@settings)
        prefixes.each do |prefix|
          inside = list(token, bucket, prefix)
          inside.ok? ? passed("Lists state under gs://#{bucket}/#{prefix}") : stop("Can't list gs://#{bucket}/#{prefix}: #{said(inside, 'error', 'message')}")
          probe(token, bucket, prefix)
        end

        named = prefixes.to_sentence(two_words_connector: " and ", last_word_connector: " and ")
        outside = list(token, bucket, OUTSIDE)
        if outside.status == 403
          passed("Refused a listing outside #{named}")
        elsif outside.ok?
          failed("Can also list outside #{named}: limit the account to #{prefixes.one? ? 'the prefix' : 'those prefixes'} (NFR-1)")
        else
          failed("The listing outside #{named} gave #{said(outside, 'error', 'message')}, not a refusal")
        end
      end

      def access_token(key)
        now = Time.current.to_i
        claims = { iss: key["client_email"], scope: SCOPE, aud: TOKEN_URI, iat: now, exp: now + 600 }
        signing_input = [ { alg: "RS256", typ: "JWT" }, claims ].map { Base64.urlsafe_encode64(_1.to_json, padding: false) }.join(".")
        signature = OpenSSL::PKey::RSA.new(key["private_key"]).sign(OpenSSL::Digest.new("SHA256"), signing_input)
        assertion = "#{signing_input}.#{Base64.urlsafe_encode64(signature, padding: false)}"
        response = http.post(TOKEN_URI, body: URI.encode_www_form(grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion:),
                                        headers: { "Content-Type" => "application/x-www-form-urlencoded" })
        stop("Google refused the key: #{said(response, 'error_description')}") unless response.ok?
        secret("google_access_token", response.json.fetch("access_token"))
      rescue OpenSSL::PKey::PKeyError
        stop("The key file's private key couldn't be read")
      end

      # Writes a probe object under the prefix and deletes it: what a root's apply does to its state there.
      def probe(token, bucket, prefix)
        object = "#{prefix}#{PROBE}#{SecureRandom.hex(6)}"
        headers = { "Authorization" => "Bearer #{token}" }
        made = http.post("#{UPLOAD}/b/#{ERB::Util.url_encode(bucket)}/o?#{URI.encode_www_form(uploadType: 'media', name: object)}",
                         body: "op-works state check\n", headers: headers.merge("Content-Type" => "text/plain"))
        stop("Can't write under gs://#{bucket}/#{prefix}: #{said(made, 'error', 'message')}") unless made.ok?
        gone = http.delete("#{API}/b/#{ERB::Util.url_encode(bucket)}/o/#{ERB::Util.url_encode(object)}", headers:)
        return passed("Writes and deletes state under gs://#{bucket}/#{prefix}") if gone.ok?

        stop("Wrote gs://#{bucket}/#{object} but can't delete it: #{said(gone, 'error', 'message')}. Delete it by hand, and let the account delete under #{prefix}")
      end

      def list(token, bucket, prefix)
        query = URI.encode_www_form(prefix:, maxResults: 1, fields: "items(name)")
        http.get("#{API}/b/#{ERB::Util.url_encode(bucket)}/o?#{query}", headers: { "Authorization" => "Bearer #{token}" })
      end
    end
  end
end
