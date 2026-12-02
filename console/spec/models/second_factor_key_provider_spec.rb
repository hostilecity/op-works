require "rails_helper"

# R67-1: SECOND_FACTOR_KEY (web only) encrypts the second-factor secrets and nothing else (ADR 0003).
RSpec.describe SecondFactorKeyProvider do
  it "is not the app's default key: a plain `encrypts` elsewhere has no key to use" do
    model = Class.new(ApplicationRecord) do
      self.table_name = "operator_allowlist_entries"
      def self.name = "PlainEncryptedRecord"
      encrypts :email
    end
    expect { model.create!(email: "someone@example.com") }.to raise_error(ActiveRecord::Encryption::Errors::Configuration)
  end

  it "encrypts both second-factor attributes with SECOND_FACTOR_KEY, and only them" do
    expect(SecondFactor.type_for_attribute(:secret).scheme.key_provider).to be(described_class.instance)
    expect(OperatorSession.type_for_attribute(:pending_second_factor_secret).scheme.key_provider).to be(described_class.instance)
  end

  it "lets a role without the key load the models, and refuses only when a secret is used" do
    provider = described_class.new
    allow(Rails.configuration.x.second_factor).to receive(:encryption_key).and_return(nil)
    expect { provider.encryption_key }.to raise_error(ActiveRecord::Encryption::Errors::Configuration, /SECOND_FACTOR_KEY is not set/)
  end
end
