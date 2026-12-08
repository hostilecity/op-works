require "rails_helper"

# The Backup bucket's credential (P5-AGENT, ADR 0018): one bundle of three keys and the age identity.
RSpec.describe Integrations::BackupBucket do
  let(:credential) { BackupBundle.credential }

  it "reads a bundle of the three keys and an age identity, and refuses anything else" do
    expect(described_class.parse(credential).keys).to match_array(described_class::KEYS)
    {
      "not json" => "must be JSON with writer, pgbackrest, reader, age_identity",
      "[]" => "must be JSON with writer, pgbackrest, reader, age_identity",
      BackupBundle.bundle.except("reader").to_json => "must be JSON with writer, pgbackrest, reader, age_identity",
      BackupBundle.credential(writer: { "type" => "user" }) => "writer must be a service account key file (JSON with type service_account)",
      BackupBundle.credential(pgbackrest: "key") => "pgbackrest must be a service account key file (JSON with type service_account)",
      BackupBundle.credential(age_identity: "age1notasecret") => "age_identity must be an age secret key (AGE-SECRET-KEY-1...)",
      BackupBundle.credential(age_identity: 7) => "age_identity must be an age secret key (AGE-SECRET-KEY-1...)"
    }.each { |bad, message| expect { described_class.parse(bad) }.to raise_error(described_class::Unreadable, message) }
  end

  it "gives the age recipient by age-keygen, and says when it can't" do
    expect(described_class.recipient(BackupBundle.identity)).to match(described_class::AGE_RECIPIENT)
    expect { described_class.recipient("AGE-SECRET-KEY-1#{'Q' * 58}") }.to raise_error(described_class::Unreadable, "age-keygen couldn't read the age identity")
    allow(Open3).to receive(:capture2e).and_raise(Errno::ENOENT)
    expect { described_class.recipient(BackupBundle.identity) }.to raise_error(described_class::Unreadable, "age-keygen isn't installed on this worker")
  end

  it "derives each instance's pgBackRest passphrase from the identity, as openssl does" do
    passphrase = described_class.passphrase(BackupBundle.identity, "shadetree")
    expect(passphrase).to match(/\A[0-9a-f]{64}\z/).and(eq(described_class.passphrase(BackupBundle.identity, "shadetree")))
    expect(passphrase).not_to eq(described_class.passphrase(BackupBundle.identity, "stg-shadetree"))
    openssl, = Open3.capture2("openssl", "dgst", "-sha256", "-hmac", BackupBundle.identity, stdin_data: "pgbackrest:shadetree")
    expect(openssl.split.last).to eq(passphrase) # the runbook's command
    # A fixed vector: a change to the derivation would orphan every pgBackRest repository.
    expect(described_class.passphrase("AGE-SECRET-KEY-1#{'Q' * 58}", "shadetree")).to eq("938140c8e96edd095239a65ddd667423e69c4fb6922c53e569f781156a548246")
  end

  it "masks each key's private lines and id, and the age identity, or the whole credential when it can't be read" do
    secrets = described_class.secrets(credential, "bundle")
    expect(secrets.keys).to include("bundle_writer", "bundle_writer_id", "bundle_reader", "bundle_pgbackrest", "bundle_age_identity")
    masker = RunLog::Masker.new(secrets)
    expect(masker.call(BackupBundle.rsa("reader").to_pem.lines[2].strip)).to eq("[bundle_reader]")
    expect(masker.call(BackupBundle.identity)).to eq("[bundle_age_identity]")
    expect(described_class.secrets("not a bundle at all", "bundle")).to eq("bundle" => "not a bundle at all")
  end
end
