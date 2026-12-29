require "rails_helper"

# A public key as it is typed (SSH-KEYS): what is taken.
RSpec.describe SshKey do
  def refusal(typed)
    described_class.read(typed)
    nil
  rescue SshKey::Refused => e
    e.message
  end

  it "takes no private key, none that is weak or isn't one, and says nothing of what was typed" do
    expect(described_class.read("  #{public_key} jane@laptop\n")).to eq(public_key)
    secret = VmAccessSupport.pair(:first).first
    expect(refusal(secret)).to eq("That's a private key. It wasn't kept. Paste the one that ends in .pub")
    not_one = "That isn't a public key. Paste the whole line, such as ssh-ed25519 AAAA…"
    [ "", nil, "hunter2 hunter2", secret.lines[1], public_key.split.first, "#{public_key[0..40]}", "ssh-ed25519 !!!", %(command="x" #{public_key}), "#{public_key}\n#{public_key(:second)}",
      "ssh-rsa #{public_key.split.last}", "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 3, "abc" ].pack("Na*Na*") ].pack('m0')}" ].each { expect(refusal(_1)).to eq(not_one), _1.to_s.first(20) }
    expect(refusal("ssh-dss AAAAB3NzaC1kc3M=")).to eq("Ssh-dss keys aren't accepted: use Ed25519")
    wire = ->(*fields) { [ fields.map { [ _1.bytesize, _1 ].pack("Na*") }.join ].pack("m0") }
    expect(refusal("ssh-rsa #{wire.("ssh-rsa", "\x01\x00\x01", "\xFF".b * 128)}")).to match(/\AA 1024-bit RSA key is too weak/)
    expect(refusal("ssh-rsa #{wire.("ssh-rsa", "\x01\x00\x01", "\xFF".b * 2048)}")).to eq("That key is too long: use Ed25519")
  end
end
