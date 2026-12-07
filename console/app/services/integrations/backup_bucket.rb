require "open3"

module Integrations
  # The Backup bucket integration's credential (ADR 0018): one JSON bundle of three service account keys and the
  # console's age identity, sealed like any credential.
  #   writer      may only create objects under pgdump/: the pg_dump VMs upload with it, and can't read, replace or
  #               delete a backup, so a compromised VM can't destroy what it has written.
  #   pgbackrest  reads and writes under pgbackrest/ only: pgBackRest expires its own backups, so it needs both.
  #   reader      reads the whole bucket: the console lists backups and restores with it.
  #   age_identity  decrypts pg_dump backups (they are encrypted to its recipient on the VM) and derives each instance's
  #               pgBackRest repository passphrase, so the owner's offline copy of it recovers everything.
  module BackupBucket
    ROLES = %w[writer pgbackrest reader].freeze
    KEYS = [ *ROLES, "age_identity" ].freeze
    AGE_IDENTITY = /\AAGE-SECRET-KEY-1[0-9A-Z]{58}\z/
    AGE_RECIPIENT = /\Aage1[0-9a-z]{58}\z/

    class Unreadable < StandardError; end

    module_function

    # The bundle as a Hash, or Unreadable naming what's wrong.
    def parse(credential)
      bundle = JSON.parse(credential.to_s)
      raise Unreadable, "must be JSON with #{KEYS.join(', ')}" unless bundle.is_a?(Hash) && bundle.keys.sort == KEYS.sort

      ROLES.each do |role|
        key = bundle[role]
        ok = key.is_a?(Hash) && key["type"] == "service_account" && key["private_key"].present? && key["client_email"].present?
        raise Unreadable, "#{role} must be a service account key file (JSON with type service_account)" unless ok
      end
      raise Unreadable, "age_identity must be an age secret key (AGE-SECRET-KEY-1...)" unless bundle["age_identity"].is_a?(String) && AGE_IDENTITY.match?(bundle["age_identity"])

      bundle
    rescue JSON::ParserError
      raise Unreadable, "must be JSON with #{KEYS.join(', ')}"
    end

    # The age recipient (public key) the VMs encrypt to, from age-keygen -y, or Unreadable.
    def recipient(identity)
      out, status = Open3.capture2e("age-keygen", "-y", stdin_data: "#{identity}\n")
      recipient = out.strip
      raise Unreadable, "age-keygen couldn't read the age identity" unless status.success? && AGE_RECIPIENT.match?(recipient)

      recipient
    rescue Errno::ENOENT
      raise Unreadable, "age-keygen isn't installed on this worker"
    end

    # The instance's pgBackRest repository passphrase: an HMAC of its name under the age identity, so it is never stored
    # and the identity alone recovers it (docs/runbooks/console-setup.md has the openssl command).
    def passphrase(identity, instance) = OpenSSL::HMAC.hexdigest("SHA256", identity, "pgbackrest:#{instance}")

    # What the run log must mask: each key's id and private key lines (a key file's short lines can't be masked on
    # their own), and the age identity.
    def secrets(credential, name)
      bundle = parse(credential)
      found = ROLES.each_with_object({}) do |role, all|
        all.merge!(Checks::StateBucket.secrets(bundle[role].to_json, "#{name}_#{role}"))
      end
      found.merge("#{name}_age_identity" => bundle["age_identity"])
    rescue Unreadable
      { name => credential.to_s }
    end
  end
end

module Integrations
  module BackupBucket
    # The worker's reads of the bucket with the reader key (P5-RUNS): listings and downloads, under a short-lived token
    # the key signs. The key is never sent anywhere.
    class Reader
      TOKEN_URI = "https://oauth2.googleapis.com/token".freeze
      SCOPE = "https://www.googleapis.com/auth/devstorage.read_only".freeze
      API = "https://storage.googleapis.com/storage/v1".freeze
      Entry = Data.define(:name, :bytes, :updated_at)

      class Refused < StandardError; end

      def initialize(bucket:, key:, beat: -> { }, on_token: ->(_) { })
        @bucket = bucket
        @key = key
        @http = Http.new(beat:)
        @on_token = on_token
      end

      # Every object under prefix, every page of the listing.
      def list(prefix)
        objects = []
        page = nil
        loop do
          query = URI.encode_www_form({ prefix:, fields: "items(name,size,updated),nextPageToken", pageToken: page }.compact)
          response = @http.get("#{API}/b/#{ERB::Util.url_encode(@bucket)}/o?#{query}", headers: auth)
          raise Refused, "listing #{prefix} gave HTTP #{response.status}" unless response.ok?

          body = response.json
          objects.concat(Array(body["items"]).map { Entry.new(name: _1["name"], bytes: _1["size"].to_i, updated_at: Time.zone.parse(_1["updated"].to_s)) })
          page = body["nextPageToken"] or break
        end
        objects
      end

      def download(name, to:)
        response = @http.download("#{API}/b/#{ERB::Util.url_encode(@bucket)}/o/#{ERB::Util.url_encode(name)}?alt=media", to:, headers: auth)
        raise Refused, "downloading #{name} gave HTTP #{response.status}" unless response.ok?
      end

      private

      def auth = { "Authorization" => "Bearer #{token}" }

      def token
        return @token if @token && @token_at > Time.current - 40.minutes

        raise Refused, "the reader key's token address isn't Google's" unless @key["token_uri"].in?([ nil, TOKEN_URI ])

        now = Time.current.to_i
        claims = { iss: @key["client_email"], scope: SCOPE, aud: TOKEN_URI, iat: now, exp: now + 3600 }
        input = [ { alg: "RS256", typ: "JWT" }, claims ].map { Base64.urlsafe_encode64(_1.to_json, padding: false) }.join(".")
        signature = OpenSSL::PKey::RSA.new(@key["private_key"]).sign(OpenSSL::Digest.new("SHA256"), input)
        response = @http.post(TOKEN_URI, body: URI.encode_www_form(grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: "#{input}.#{Base64.urlsafe_encode64(signature, padding: false)}"),
                                         headers: { "Content-Type" => "application/x-www-form-urlencoded" })
        raise Refused, "Google refused the reader key (HTTP #{response.status})" unless response.ok?

        @token_at = Time.current
        @token = response.json.fetch("access_token").tap { @on_token.call(_1) }
      end
    end
  end
end
