# Seals provider credentials so the web container can store them but never read them (FR-S.5, ADR 0003, AC-1.3).
#
# A sealed box: each value is encrypted to the worker's X25519 public key with a fresh ephemeral key, HKDF-SHA256 and
# AES-256-GCM. The web container holds only the public key (CREDENTIALS_PUBLIC_KEY), so it can seal; only the worker
# holds the private key (CREDENTIALS_PRIVATE_KEY) and can open. Each box is bound to its context (the integration it
# belongs to) as additional authenticated data, so a box copied onto another integration fails to open.
#
# Format (binary): "OWC1" | ephemeral public key (32) | nonce (12) | tag (16) | ciphertext.
# Keys travel as base64 of their raw 32 bytes. `bin/rails credentials:keypair` makes a pair.
module CredentialBox
  class Error < StandardError; end
  class NoKey < Error; end
  class Unreadable < Error; end

  MAGIC = "OWC1".b
  KEY_BYTES = 32
  NONCE_BYTES = 12
  TAG_BYTES = 16
  HEADER = MAGIC.bytesize + KEY_BYTES + NONCE_BYTES + TAG_BYTES

  module_function

  # to: the worker's key, or a request's own (SealedHandover).
  def seal(plaintext, context:, to: public_key)
    recipient = to
    ephemeral = OpenSSL::PKey.generate_key("X25519")
    nonce = SecureRandom.random_bytes(NONCE_BYTES)
    cipher = OpenSSL::Cipher.new("aes-256-gcm").encrypt
    cipher.key = derive(ephemeral.derive(recipient), ephemeral.raw_public_key, recipient.raw_public_key, context)
    cipher.iv = nonce
    cipher.auth_data = aad(context)
    ciphertext = cipher.update(plaintext.to_s.b) + cipher.final
    MAGIC + ephemeral.raw_public_key + nonce + cipher.auth_tag(TAG_BYTES) + ciphertext
  end

  # Worker only: raises NoKey anywhere the private key is absent (the web container), Unreadable if the box was
  # changed, belongs to another context, or was sealed to another key.
  def open(box, context:, with: nil)
    box = box.to_s.b
    raise Unreadable, "not a sealed credential" unless box.bytesize > HEADER && box.start_with?(MAGIC)

    ephemeral_raw, nonce, tag = box.byteslice(4, KEY_BYTES), box.byteslice(36, NONCE_BYTES), box.byteslice(48, TAG_BYTES)
    key = with || private_key
    ephemeral = OpenSSL::PKey.new_raw_public_key("X25519", ephemeral_raw)
    cipher = OpenSSL::Cipher.new("aes-256-gcm").decrypt
    cipher.key = derive(key.derive(ephemeral), ephemeral_raw, key.raw_public_key, context)
    cipher.iv = nonce
    cipher.auth_tag = tag
    cipher.auth_data = aad(context)
    (cipher.update(box.byteslice(HEADER..)) + cipher.final).force_encoding(Encoding::UTF_8)
  rescue OpenSSL::Cipher::CipherError, OpenSSL::PKey::PKeyError
    raise Unreadable, "the credential could not be opened with this key"
  end

  # At boot in production: the worker must have the private key, and any other role (web) must not, since it could then
  # read every credential. Both must be a real pair, not the example one, and belong together (review R73-8). Raises
  # rather than run any other way.
  def check_role!(env)
    raise NoKey, "Set CREDENTIALS_PUBLIC_KEY (bin/rails credentials:keypair)" if env["CREDENTIALS_PUBLIC_KEY"].blank?
    raise Error, "CREDENTIALS_PUBLIC_KEY is the public example key; make a pair with bin/rails credentials:keypair" if env["CREDENTIALS_PUBLIC_KEY"].strip == Rails.configuration.x.credentials.example_public_key

    public_key
    if env["CONSOLE_ROLE"] == "worker"
      raise NoKey, "Set CREDENTIALS_PRIVATE_KEY on the worker (bin/rails credentials:keypair)" if env["CREDENTIALS_PRIVATE_KEY"].blank?
      raise Error, "CREDENTIALS_PRIVATE_KEY doesn't belong to CREDENTIALS_PUBLIC_KEY" unless private_key.raw_public_key == public_key.raw_public_key
    elsif env["CREDENTIALS_PRIVATE_KEY"].present?
      raise Error, "CREDENTIALS_PRIVATE_KEY belongs to the worker only (ADR 0003); remove it from this role"
    end
    true
  end

  # [public, private], each as base64 of the raw key.
  def generate_keypair
    key = OpenSSL::PKey.generate_key("X25519")
    [ Base64.strict_encode64(key.raw_public_key), Base64.strict_encode64(key.raw_private_key) ]
  end

  def public_key = OpenSSL::PKey.new_raw_public_key("X25519", decode(key_setting(:public), "CREDENTIALS_PUBLIC_KEY"))

  def private_key = OpenSSL::PKey.new_raw_private_key("X25519", decode(key_setting(:private), "CREDENTIALS_PRIVATE_KEY"))

  def can_open? = key_setting(:private).present?

  def derive(shared, ephemeral_raw, recipient_raw, context)
    OpenSSL::KDF.hkdf(shared, salt: ephemeral_raw + recipient_raw, info: aad(context), length: KEY_BYTES, hash: "SHA256")
  end

  def aad(context) = "op-works credential v1|#{context}".b

  def key_setting(which) = Rails.configuration.x.credentials.public_send(:"#{which}_key")

  def decode(value, name)
    raise NoKey, "#{name} is not set#{' (only the worker holds it)' if name.include?('PRIVATE')}" if value.blank?

    raw = Base64.strict_decode64(value.to_s.strip)
    raise NoKey, "#{name} is not a 32-byte key" unless raw.bytesize == KEY_BYTES

    raw
  rescue ArgumentError
    raise NoKey, "#{name} is not base64"
  end
end
