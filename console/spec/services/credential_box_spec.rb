require "rails_helper"

# Sealed provider credentials (P1-INTEGRATIONS, FR-S.5, ADR 0003, AC-1.3).
RSpec.describe CredentialBox do
  let(:context) { "integration:github" }

  def with_keys(public_key: Rails.configuration.x.credentials.public_key, private_key: Rails.configuration.x.credentials.private_key)
    settings = Rails.configuration.x.credentials
    saved = [ settings.public_key, settings.private_key ]
    settings.public_key, settings.private_key = public_key, private_key
    yield
  ensure
    settings.public_key, settings.private_key = saved
  end

  it "seals a value only the private key opens, differently each time" do
    first, second = described_class.seal("github_pat_example", context:), described_class.seal("github_pat_example", context:)
    expect(first).not_to eq(second)
    expect(first).not_to include("github_pat_example")
    expect(described_class.open(first, context:)).to eq("github_pat_example")
    expect(described_class.open(described_class.seal("pässwörd", context:), context:)).to eq("pässwörd")
  end

  it "seals with the public key alone, as the web container does, and can't open there" do
    with_keys(private_key: nil) do
      box = described_class.seal("github_pat_example", context:)
      expect(described_class.can_open?).to be(false)
      expect { described_class.open(box, context:) }.to raise_error(CredentialBox::NoKey, /only the worker holds it/)
    end
  end

  it "won't open a box under another context, changed, or sealed to another key" do
    box = described_class.seal("github_pat_example", context:)
    expect { described_class.open(box, context: "integration:cloudflare") }.to raise_error(CredentialBox::Unreadable)
    tampered = box.dup.tap { _1.setbyte(-1, _1.getbyte(-1) ^ 1) }
    expect { described_class.open(tampered, context:) }.to raise_error(CredentialBox::Unreadable)
    expect { described_class.open("not a box", context:) }.to raise_error(CredentialBox::Unreadable, "not a sealed credential")
    other_public, other_private = described_class.generate_keypair
    with_keys(public_key: other_public, private_key: other_private) do
      expect { described_class.open(box, context:) }.to raise_error(CredentialBox::Unreadable)
    end
  end

  it "refuses keys that aren't 32 bytes of base64" do
    with_keys(public_key: "not base64!") { expect { described_class.seal("x", context:) }.to raise_error(CredentialBox::NoKey, /not base64/) }
    with_keys(public_key: Base64.strict_encode64("short")) { expect { described_class.seal("x", context:) }.to raise_error(CredentialBox::NoKey, /32-byte/) }
    with_keys(public_key: nil) { expect { described_class.seal("x", context:) }.to raise_error(CredentialBox::NoKey, "CREDENTIALS_PUBLIC_KEY is not set") }
  end

  describe ".check_role!" do
    let(:pair) { described_class.generate_keypair }

    it "boots the worker with both keys, and web with the public key only" do
      with_keys(public_key: pair.first, private_key: pair.last) do
        expect(described_class.check_role!("CONSOLE_ROLE" => "worker", "CREDENTIALS_PUBLIC_KEY" => pair.first, "CREDENTIALS_PRIVATE_KEY" => pair.last)).to be(true)
        expect(described_class.check_role!("CREDENTIALS_PUBLIC_KEY" => pair.first)).to be(true)
      end
    end

    it "refuses a web container given the private key, a worker without it, and either without the public key" do
      expect { described_class.check_role!("CREDENTIALS_PUBLIC_KEY" => pair.first, "CREDENTIALS_PRIVATE_KEY" => pair.last) }
        .to raise_error(CredentialBox::Error, /worker only/)
      expect { described_class.check_role!("CONSOLE_ROLE" => "worker", "CREDENTIALS_PUBLIC_KEY" => pair.first) }.to raise_error(CredentialBox::NoKey, /on the worker/)
      expect { described_class.check_role!({}) }.to raise_error(CredentialBox::NoKey, /CREDENTIALS_PUBLIC_KEY/)
    end
  end
end
