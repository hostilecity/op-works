# A Backup bucket credential for specs (ADR 0018): three service account keys and a fresh age identity, made once per
# run with age-keygen, which CI and the worker image install.
module BackupBundle
  module_function

  def identity
    @identity ||= `age-keygen 2>/dev/null`.lines.map(&:strip).find { _1.start_with?("AGE-SECRET-KEY-1") } || raise("age-keygen isn't installed")
  end

  def rsa(role) = (@rsa ||= {})[role] ||= OpenSSL::PKey::RSA.new(2048)

  def key(role) = { "type" => "service_account", "private_key_id" => "#{role}-0123456789abcdef0123456789abcdef", "private_key" => rsa(role).to_pem,
                    "client_email" => "#{role}@example.iam.gserviceaccount.com", "token_uri" => "https://oauth2.googleapis.com/token" }

  def bundle = { "writer" => key("writer"), "pgbackrest" => key("pgbackrest"), "reader" => key("reader"), "age_identity" => identity }

  def credential(**overrides) = bundle.merge(overrides.stringify_keys).to_json
end
