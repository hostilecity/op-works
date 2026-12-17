module Integrations
  module Checks
    # The Backup bucket (ADR 0018, NFR-1): each of the bundle's keys can do what it is for and, where Google shows it,
    # no more. The writer uploads a small object under pgdump/daily/_check/ (the daily lifecycle rule removes it) and is
    # refused reading and deleting it; the reader lists and reads it and is refused deleting it; pgBackRest's key lists
    # pgbackrest/ and is refused pgdump/. The age identity gives the recipient the VMs encrypt to. The keys sign
    # short-lived token requests; they are never sent anywhere.
    class BackupBucket < StateBucket
      API = StateBucket::API
      UPLOAD = "https://storage.googleapis.com/upload/storage/v1".freeze

      def self.secrets(credential, name) = Integrations::BackupBucket.secrets(credential, name)

      private

      def checks
        bundle = begin
          Integrations::BackupBucket.parse(@credential)
        rescue Integrations::BackupBucket::Unreadable => e
          stop("The bundle #{e.message}")
        end
        @bucket = @settings.fetch("bucket")
        recipient = begin
          Integrations::BackupBucket.recipient(bundle["age_identity"])
        rescue Integrations::BackupBucket::Unreadable => e
          stop("The age identity can't be used: #{e.message}")
        end
        passed("The age identity's recipient, which the instances encrypt pg_dump backups to: #{recipient}")

        writer, reader, pgbackrest = %w[writer reader pgbackrest].map { |role| token_for(role, bundle[role]) }
        object = "pgdump/daily/_check/#{Time.current.utc.strftime('%Y%m%dT%H%M%SZ')}.txt"
        writer_checks(writer, object)
        reader_checks(reader, object)
        pgbackrest_checks(pgbackrest)
      end

      def token_for(role, key)
        stop("The #{role} key's token address isn't Google's: refusing to sign a request for it") unless key["token_uri"].in?([ nil, TOKEN_URI ])
        token = access_token(key)
        passed("The #{role} key signs in as #{key['client_email']}")
        token
      end

      def writer_checks(token, object)
        made = http.post("#{UPLOAD}/b/#{bucket_path}/o?#{URI.encode_www_form(uploadType: 'media', name: object)}",
                         body: "op-works check\n", headers: auth(token).merge("Content-Type" => "text/plain"))
        made.ok? ? passed("The writer uploads under pgdump/ (#{object})") : stop("The writer can't upload under pgdump/: #{said(made, 'error', 'message')}")
        refused("The writer", "read a backup", http.get(object_url(object, media: true), headers: auth(token)))
        refused("The writer", "delete a backup", http.delete(object_url(object), headers: auth(token)))
      end

      def reader_checks(token, object)
        listing = list(token, @bucket, "pgdump/")
        listing.ok? ? passed("The reader lists pgdump/") : failed("The reader can't list pgdump/: #{said(listing, 'error', 'message')}")
        read = http.get(object_url(object, media: true), headers: auth(token))
        read.ok? ? passed("The reader reads the writer's upload") : failed("The reader can't read #{object}: #{said(read, 'error', 'message')}")
        refused("The reader", "delete a backup", http.delete(object_url(object), headers: auth(token)))
      end

      def pgbackrest_checks(token)
        inside = list(token, @bucket, "pgbackrest/")
        inside.ok? ? passed("pgBackRest's key lists pgbackrest/") : failed("pgBackRest's key can't list pgbackrest/: #{said(inside, 'error', 'message')}")
        refused("pgBackRest's key", "list pgdump/", list(token, @bucket, "pgdump/"))
      end

      # A 403 passes; success fails as more access than the key needs; anything else fails as not a refusal.
      def refused(who, what, response)
        if response.status == 403
          passed("#{who} is refused: can't #{what}")
        elsif response.ok? || response.status == 204
          failed("#{who} can #{what}: take that permission away (NFR-1)")
        else
          failed("#{who} trying to #{what} gave #{said(response, 'error', 'message')}, not a refusal")
        end
      end

      def auth(token) = { "Authorization" => "Bearer #{token}" }

      def bucket_path = ERB::Util.url_encode(@bucket)

      def object_url(object, media: false) = "#{API}/b/#{bucket_path}/o/#{ERB::Util.url_encode(object)}#{'?alt=media' if media}"
    end
  end
end
