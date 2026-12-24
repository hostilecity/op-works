module Integrations
  # The providers Settings can hold, one integration each (FR-S.5): the connection details an operator types (checked
  # here, never free text that reaches a shell), the one credential each needs, and the checker that tests it on the
  # worker (Runs::IntegrationCheckJob).
  module Catalog
    # optional: may be left blank (stored as nil). destination: decides where the credential is sent, so it is bound
    # into the sealed box and a change needs the credential typed again (review R73-1). bound_when_blank: false leaves a
    # blank value out of the box's context, for a destination field added after credentials were saved, so those still
    # open while it is blank; set, it is bound like any other (review R100-1). former: the name the field was saved under
    # before a rename, which still counts as saved until the operator saves the integration again (and a data migration
    # copies it across), so a rename never unsets an integration.
    Field = Data.define(:name, :label, :kind, :hint, :optional, :destination, :bound_when_blank, :former) do
      def initialize(name:, label:, kind:, hint: nil, optional: false, destination: false, bound_when_blank: true, former: nil) = super

      # Whether settings hold a value for it, under its name or its former one.
      def saved?(settings) = settings.key?(name) || (!former.nil? && settings.key?(former))
    end
    Secret = Data.define(:name, :label, :kind, :hint) do
      def initialize(name:, label:, kind: :password, hint: nil) = super

      # Its form fields, as the page without a script asks for them again (SecondFactorRequired).
      def inputs
        return KEY_SECRET.map { |part, (label, _)| { name: "integration[secret][#{part}]", label:, area: false } } if kind == :key_secret

        [ { name: "integration[secret]", label:, area: kind != :password } ]
      end
    end
    # purpose: what it is for, in one line (NEW-LOOK). note: one line under the credential (the GitHub App's permissions).
    # compact: its page shows only its fields and its last test, as its mockup has it (integrations-github-app.html, owner 2026-12-19: help text kept to a minimum).
    Provider = Data.define(:key, :label, :purpose, :fields, :secret, :checker_name, :checks, :note, :compact) do
      def initialize(note: nil, compact: false, **rest) = super

      def checker = checker_name.constantize

      def field(name) = fields.find { _1.name == name.to_s }

      def destination_fields = fields.select(&:destination)

      # The sealed box's context: a box opens only for this provider and the destination it was saved for, so neither
      # a save that changes the address nor a direct write to the settings can send the credential elsewhere.
      def context(settings = {})
        bound = destination_fields.reject { !_1.bound_when_blank && settings[_1.name].blank? }
        [ "integration:#{key}", *bound.map { "#{_1.name}=#{settings[_1.name]}" } ].join("|")
      end
    end

    HOST = /\A(?=.{1,253}(?::\d{1,5})?\z)[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*(?::\d{1,5})?\z/
    DOMAIN = /\A(?=.{1,253}\z)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z/
    REPOSITORY = %r{\A[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})/[A-Za-z0-9._-]{1,100}\z}
    BUCKET = /\A[a-z0-9][a-z0-9._-]{1,61}[a-z0-9]\z/
    PREFIX = %r{\A(?:[A-Za-z0-9._-]+/)+\z}
    USERNAME = /\A[A-Za-z0-9._@\\-]{1,64}\z/
    UNIX_USER = /\A[a-z_][a-z0-9_-]{0,31}\z/
    # A :key_secret credential's two boxes, each with what it must look like: typed apart, sealed together as key:secret.
    KEY_SECRET = { "key" => [ "API key", /\A[A-Za-z0-9+\/=]{16,128}\z/ ], "secret" => [ "API secret", /\A[A-Za-z0-9+\/=]{16,256}\z/ ] }.freeze
    # A GitHub App's private key as GitHub gives it (the .pem file): PKCS#1, or PKCS#8.
    PEM_PRIVATE_KEY = /\A-----BEGIN (RSA )?PRIVATE KEY-----\r?\n[A-Za-z0-9+\/=\r\n]+-----END \1PRIVATE KEY-----\z/
    APP_ID = /\A[1-9][0-9]{0,11}\z/
    SSH_PRIVATE_KEY = /\A-----BEGIN OPENSSH PRIVATE KEY-----\r?\n[A-Za-z0-9+\/=\r\n]+-----END OPENSSH PRIVATE KEY-----\z/

    PROVIDERS = [
      Provider.new(
        key: "vsphere", label: "ESXi host", purpose: "Creates and changes instances", checker_name: "Integrations::Checks::Vsphere",
        fields: [
          Field.new(name: "server", label: "Server", kind: :host, hint: "The host's name, as Terraform's vsphere_server", destination: true),
          Field.new(name: "user", label: "User", kind: :username, hint: "A dedicated account, not root"),
          Field.new(name: "certificate_sha256", label: "Certificate fingerprint (SHA-256)", kind: :fingerprint, optional: true, destination: true,
                    hint: "For a self-signed host certificate: only this certificate is accepted. A test of an untrusted host shows its fingerprint.")
        ],
        secret: Secret.new(name: "password", label: "Password"),
        checks: [ "Signs in to the host's vSphere API", "Not root; holds what Terraform needs and nothing that changes the host's configuration or permissions",
                  "Whether it may take a volume off an instance, which only Detach needs" ]
      ),
      Provider.new(
        key: "vsphere_network", label: "ESXi host networking", purpose: "Makes tenants' networks on the host", checker_name: "Integrations::Checks::VsphereNetwork",
        fields: [
          Field.new(name: "server", label: "Server", kind: :host, hint: "The same host as the ESXi host integration", destination: true),
          Field.new(name: "user", label: "User", kind: :username, hint: "op-works-net: a role with Host.Config.Network alone (ADR 0021)"),
          Field.new(name: "certificate_sha256", label: "Certificate fingerprint (SHA-256)", kind: :fingerprint, optional: true, destination: true,
                    hint: "For a self-signed host certificate: only this certificate is accepted.")
        ],
        secret: Secret.new(name: "password", label: "Password"),
        checks: [ "Signs in to the host's vSphere API", "Holds Host.Config.Network for tenants' port groups, and can't manage VMs, change other host configuration or change permissions" ]
      ),
      # The GitHub App (RUNNER-REGISTRATION-SCOPE, GITHUB-APP-REPLACES-TOKEN, ADR 0003 as amended): it registers runners
      # and fills their dropdowns, and does the infrastructure repository's clone, push, pull requests and CI reads.
      Provider.new(
        key: "github_app", label: "GitHub", purpose: "Keeps every change", checker_name: "Integrations::Checks::GithubApp", compact: true,
        fields: [
          Field.new(name: "app_id", label: "App ID", kind: :app_id),
          # Bound into the sealed key (a destination): the worker's tokens are narrowed to this repository alone, so
          # changing it needs the key typed again (review of #348).
          Field.new(name: "repository", label: "Infrastructure repository", kind: :repository, hint: "owner/name", destination: true)
        ],
        secret: Secret.new(name: "private_key", label: "Private key", kind: :pem, hint: "The .pem file from the app's settings"),
        note: "Permissions: Contents, Pull requests, Self-hosted runners, Administration (read/write); Actions, Metadata (read)",
        checks: [ "Signs in as the app and lists its installations and their repositories", "Each installation has the app's permissions",
                  "Mints a token for the infrastructure repository alone with its permissions, and reads Infra CI's workflow runs with it" ]
      ),
      Provider.new(
        key: "cloudflare", label: "Cloudflare", purpose: "Names, tunnels and access", checker_name: "Integrations::Checks::Cloudflare",
        fields: [ Field.new(name: "zones", label: "Zones", kind: :zones, hint: "The DNS zones instances' records may go in, separated by commas: Request instance offers each one the test reaches") ],
        secret: Secret.new(name: "api_token", label: "API token",
                           hint: "Zone Read and DNS Edit on these zones only, and on their account Cloudflare Tunnel Edit, for Cloudflare Tunnel, and Access: Apps and Policies Edit " \
                                 "and Access: Identity Providers Read, for Cloudflare Access (NFR-1, ADR 0025)"),
        checks: [ "The token is active, looks each zone up by name and reads DNS in it", "Sees no zone outside these", "Lists Cloudflare Tunnels in the zones' account",
                  "Lists the account's Access applications and identity providers, writing nothing (Cloudflare Access)" ]
      ),
      Provider.new(
        key: "state_bucket", label: "State bucket", purpose: "Terraform's record of what exists", checker_name: "Integrations::Checks::StateBucket",
        fields: [
          Field.new(name: "bucket", label: "Bucket", kind: :bucket),
          Field.new(name: "prefixes", label: "Prefixes", kind: :prefixes, former: "prefix", # one prefix before TENANT-CREATE
                    hint: "Where state lives, each ending in /, separated by commas: projects/ for legacy tenants' and the system roots' state (projects/<name>), " \
                          "tenants/ for new tenants' (tenants/<name>). Create tenant needs tenants/")
        ],
        secret: Secret.new(name: "service_account_key", label: "Service account key", kind: :json,
                           hint: "The key file's JSON, for an account limited to projects/ and tenants/: it must reach both (NFR-1)"),
        checks: [ "Lists state under each prefix, and writes and deletes a probe object there", "Refused a listing outside them all" ]
      ),
      Provider.new(
        key: "fleet_cmdb", label: "fleet-cmdb", purpose: "Tracks each instance's security", checker_name: "Integrations::Checks::FleetCmdb",
        fields: [
          Field.new(name: "url", label: "API address", kind: :url, destination: true,
                    hint: "fleet-cmdb's private agent hostname, https://. Never its public dashboard name below: the credential would go through the tunnel"),
          # Not where the credential goes, so not a destination: the guard on the API address, and where Open in fleet-cmdb
          # links go (owner, 2026-12-17: it was fleet_cmdb_dashboard_url in config/console.yml).
          Field.new(name: "dashboard_url", label: "Public dashboard address", kind: :origin,
                    hint: "fleet-cmdb's public dashboard name, https:// (for example https://fleet.example.com): where Open in fleet-cmdb links go. " \
                          "Saving refuses an API address with this name"),
          Field.new(name: "certificate_sha256", label: "Certificate fingerprint (SHA-256)", kind: :fingerprint, optional: true, destination: true,
                    bound_when_blank: false,
                    hint: "For a certificate the console doesn't trust, such as a Cloudflare Origin one: only this certificate is accepted. " \
                          "A test of an untrusted host shows its fingerprint; compare it with openssl x509 -noout -fingerprint -sha256 -in " \
                          "the certificate on the server. A new certificate needs a new pin, and the credential typed again.")
        ],
        secret: Secret.new(name: "api_token", label: "Service credential",
                           hint: "From fleet-cmdb's Settings, Service credentials (its ADR 0033), with the scopes hosts:read, hosts:preregister, hosts:retire and hosts:reenroll. " \
                                 "When it is replaced or expires, save the new one here (ADR 0015)"),
        checks: [ "Reads hosts through fleet-cmdb's operator API", "Holds hosts:preregister, hosts:retire and hosts:reenroll (ADR 0015)" ]
      ),
      Provider.new(
        key: "opnsense", label: "OPNsense", purpose: "Networks and firewall rules", checker_name: "Integrations::Checks::Opnsense",
        fields: [
          Field.new(name: "url", label: "Address", kind: :url, destination: true, hint: "The firewall's web address, https://, as the worker reaches it on the LAN"),
          Field.new(name: "certificate_sha256", label: "Certificate fingerprint (SHA-256)", kind: :fingerprint, optional: true, destination: true,
                    hint: "For OPNsense's own self-signed certificate: only this certificate is accepted. A test of an untrusted address shows its fingerprint.")
        ],
        secret: Secret.new(name: "api_key", label: "API key and secret", kind: :key_secret,
                           hint: "From System, Access, Users, API keys, for a user that holds only the privileges " \
                                 "#{Integrations::Checks::Opnsense::PRIVILEGES} (ADR 0016, NFR-1)"),
        checks: [ "Reads firewall rules and port forwards, and may edit aliases, through OPNsense's API", "Refused the system and firmware APIs (NFR-1)" ]
      ),
      Provider.new(
        key: "vm_access", label: "Instance access (SSH)", purpose: "Signs in to your instances", checker_name: "Integrations::Checks::VmAccess",
        fields: [ Field.new(name: "user", label: "User", kind: :unix_user, hint: "The admin user cloud-init creates on every instance (admin_user in tf-config/shared.tfvars). New images give it passwordless sudo; after changing it, build a new image") ],
        secret: Secret.new(name: "private_key", label: "Private key", kind: :ssh_private_key,
                           hint: "An unencrypted OpenSSH private key used only by the console's worker, such as one from ssh-keygen -t ed25519 -N ''. " \
                                 "Every new or rebuilt instance gets its public key. One made before the key needs it added to its authorized_keys."),
        checks: [ "An unencrypted Ed25519, ECDSA or RSA (3072 bits or more) key", "Shows the public key to put on the instances" ]
      ),
      Provider.new(
        key: "backup_bucket", label: "Backup bucket", purpose: "Backups of your databases", checker_name: "Integrations::Checks::BackupBucket",
        fields: [ Field.new(name: "bucket", label: "Bucket", kind: :bucket, destination: true, hint: "The Cloud Storage bucket for database backups, kept apart from the state bucket") ],
        secret: Secret.new(name: "bundle", label: "Keys and age identity", kind: :backup_bundle,
                           hint: "JSON: {\"writer\": <key file>, \"pgbackrest\": <key file>, \"reader\": <key file>, \"age_identity\": \"AGE-SECRET-KEY-1...\"}. " \
                                 "docs/runbooks/console-setup.md, Backup bucket, has each account's roles. Keep an offline copy of the age identity: " \
                                 "without it no backup can be read."),
        checks: [ "The writer uploads under pgdump/ and is refused reading or deleting", "The reader reads and is refused deleting",
                  "pgBackRest's key lists pgbackrest/ and is refused pgdump/", "Shows the age recipient the instances encrypt to" ]
      )
    ].freeze

    BY_KEY = PROVIDERS.index_by(&:key).freeze

    module_function

    def keys = BY_KEY.keys

    def fetch(key) = BY_KEY.fetch(key.to_s)

    # [clean settings, errors by field] for what an operator typed. Every field is required except booleans.
    def clean(provider, raw)
      raw = raw.to_unsafe_h if raw.is_a?(ActionController::Parameters)
      raw = {} if raw.nil?
      return [ {}, { "settings" => "must be a set of named values" } ] unless raw.is_a?(Hash)

      raw = raw.transform_keys(&:to_s)
      errors = (raw.keys - provider.fields.map(&:name)).index_with { "is not a setting of #{provider.label}" }
      values = {}
      provider.fields.each do |field|
        value, error = check(field, raw[field.name])
        error ? errors[field.name] = error : values[field.name] = value
      end
      public_name_guard(provider, values, errors)
      [ values, errors ]
    end

    # fleet-cmdb's API address is refused when its host is the public dashboard's, typed beside it, so the service
    # credential never goes through the tunnel (ADR 0015, review R107-S4).
    def public_name_guard(provider, values, errors)
      return unless provider.key == "fleet_cmdb" && values["url"] && public_dashboard?(values["url"], values["dashboard_url"])

      values.delete("url")
      errors["url"] = "must be fleet-cmdb's private agent hostname, not its public dashboard name"
    end

    def check(field, value)
      return [ ActiveModel::Type::Boolean.new.cast(value) == true, nil ] if field.kind == :boolean
      return [ nil, nil ] if field.optional && (value.nil? || (value.is_a?(String) && value.strip.empty?))
      return [ nil, "can't be blank" ] unless value.is_a?(String) && value.strip.present?

      value = value.strip
      case field.kind
      when :host then match(value.downcase, HOST, "must be a host name, optionally with :port")
      when :username then match(value, USERNAME, "must be a user name: letters, digits and . _ @ \\ -")
      when :unix_user then match(value, UNIX_USER, "must be a Linux user name: lowercase letters, digits, _ and -")
      when :repository then match(value, REPOSITORY, "must be owner/name")
      when :app_id then match(value, APP_ID, "must be the app's ID, a number")
      when :bucket then match(value, BUCKET, "must be a bucket name")
      when :prefixes then prefixes(value)
      when :url then url(value)
      when :origin then origin(value)
      when :fingerprint then fingerprint(value)
      when :zones then zones(value)
      end
    end

    def match(value, pattern, message) = value.match?(pattern) ? [ value, nil ] : [ nil, message ]

    def url(value)
      uri = URI.parse(value)
      ok = uri.is_a?(URI::HTTPS) && uri.host.to_s.downcase.match?(HOST) && uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil?
      ok ? [ "https://#{uri.host.downcase}#{":#{uri.port}" unless uri.port == 443}#{uri.path.chomp('/')}", nil ] : [ nil, "must be an https:// address with no user, query or fragment" ]
    rescue URI::InvalidURIError
      [ nil, "must be an https:// address with no user, query or fragment" ]
    end

    # An https:// address with no path, as a link's base: fleet-cmdb's public dashboard.
    def origin(value)
      clean, error = url(value)
      return [ nil, error ] if error

      URI.parse(clean).path.empty? ? [ clean, nil ] : [ nil, "must be an https:// address with no path" ]
    end

    # Whether url's host is the public dashboard's (dashboard_url, the integration's own setting), a trailing dot ignored
    # on either.
    def public_dashboard?(url, dashboard_url)
      dashboard = host_of(dashboard_url)
      dashboard.present? && URI.parse(url.to_s).host.to_s.chomp(".").casecmp?(dashboard)
    rescue URI::InvalidURIError
      false
    end

    # The public dashboard's host in fleet-cmdb's settings, or nil when it isn't saved (an integration saved before the
    # field existed) or unreadable. Without it the guard above can't work, so fleet-cmdb writes stay off until it is
    # saved (the integration isn't set up, Integrations::FleetCmdb.ready?, review R107-N3).
    def public_dashboard_host(settings) = host_of(settings.to_h["dashboard_url"])

    def host_of(url)
      URI.parse(url.to_s).host&.chomp(".").presence
    rescue URI::InvalidURIError
      nil
    end

    def fingerprint(value)
      hex = value.upcase.delete(": ")
      hex.match?(/\A[0-9A-F]{64}\z/) ? [ hex.scan(/../).join(":"), nil ] : [ nil, "must be a SHA-256 fingerprint: 64 hexadecimal digits" ]
    end

    # State prefixes (TENANT-CREATE): each a path ending in /, as projects/ and tenants/, none inside another.
    def prefixes(value)
      list = value.split(/[\s,]+/).reject(&:empty?).uniq.sort
      bad = list.grep_v(PREFIX)
      return [ nil, "#{bad.join(', ')} #{bad.one? ? "isn't a path" : "aren't paths"} ending in /, such as projects/" ] if bad.any?
      return [ nil, "can't be blank" ] if list.empty?
      return [ nil, "mustn't list a prefix inside another" ] if list.combination(2).any? { |a, b| b.start_with?(a) }

      [ list, nil ]
    end

    def zones(value)
      list = value.split(/[\s,]+/).map(&:downcase).reject(&:empty?).uniq.sort
      bad = list.grep_v(DOMAIN)
      return [ nil, "#{bad.join(', ')} #{bad.one? ? 'is not a domain' : 'are not domains'}" ] if bad.any?
      return [ nil, "can't be blank" ] if list.empty?

      [ list, nil ]
    end

    # A credential as typed: refused unless it's sensible for its kind. Returns [value, error].
    def check_secret(secret, value)
      return key_secret(value) if secret.kind == :key_secret
      return [ nil, nil ] if value.nil? || value == "" # blank keeps the saved one
      return [ nil, "must be text" ] unless value.is_a?(String)
      return [ nil, nil ] if value.strip.empty?
      return [ nil, "is too long" ] if value.bytesize > 16_384

      case secret.kind
      when :pem
        value = value.strip.gsub("\r\n", "\n")
        value.match?(PEM_PRIVATE_KEY) ? [ "#{value}\n", nil ] : [ nil, "must be the app's private key (-----BEGIN RSA PRIVATE KEY-----)" ]
      when :ssh_private_key
        value = value.strip.gsub("\r\n", "\n")
        value.match?(SSH_PRIVATE_KEY) ? [ "#{value}\n", nil ] : [ nil, "must be an OpenSSH private key (-----BEGIN OPENSSH PRIVATE KEY-----)" ]
      when :backup_bundle
        Integrations::BackupBucket.parse(value)
        [ value.strip, nil ]
      when :json
        parsed = JSON.parse(value)
        ok = parsed.is_a?(Hash) && parsed["type"] == "service_account" && parsed["private_key"].present? && parsed["client_email"].present?
        ok ? [ value.strip, nil ] : [ nil, "must be a service account key file (JSON with type service_account)" ]
      else
        value = value.strip
        value.length >= 8 && !value.match?(/\s/) ? [ value, nil ] : [ nil, "must be at least 8 characters, with no spaces" ]
      end
    rescue JSON::ParserError
      [ nil, "must be a service account key file (JSON with type service_account)" ]
    rescue Integrations::BackupBucket::Unreadable => e
      [ nil, e.message ]
    end

    # { "key" =>, "secret" => } as typed, to "key:secret". OPNsense's downloaded file has key=... and secret=... lines, so a
    # part pasted with its name is taken too. Both blank keeps the saved pair.
    def key_secret(value)
      return [ nil, nil ] if value.blank?
      return [ nil, "must be text" ] unless value.respond_to?(:key?) && KEY_SECRET.keys.all? { value[_1].nil? || value[_1].is_a?(String) }

      parts = KEY_SECRET.keys.index_with { value[_1].to_s.strip.delete_prefix("#{_1}=") }
      return [ nil, nil ] if parts.values.all?(&:empty?)

      blank = parts.key("")
      return [ nil, "must be typed together: the #{KEY_SECRET[blank].first} is blank" ] if blank

      bad = KEY_SECRET.filter_map { |part, (label, pattern)| label unless parts[part].match?(pattern) }
      bad.empty? ? [ parts.values.join(":"), nil ] : [ nil, "must be as OPNsense made them: check the #{bad.join(' and the ')}" ]
    end
  end
end
