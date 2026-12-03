# An email address allowed to sign in to the dashboard (FR-S.3, ADR 0006). Managed from the command line
# (bin/rails operators:allow, operators:disallow). Removing an entry signs that
# operator out on their next request.
class OperatorAllowlistEntry < ApplicationRecord
  EMAIL_FORMAT = /\A[^@\s]+@[^@\s]+\.[^@\s]+\z/

  validates :email, presence: true, length: { maximum: 254 }, format: { with: EMAIL_FORMAT }, uniqueness: true

  def self.normalize(email) = email.to_s.strip.downcase

  def self.allowed?(email) = exists?(email: normalize(email))

  def self.allow!(email) = create!(email: normalize(email))

  # Returns false when the email was not on the list.
  def self.disallow!(email)
    transaction(requires_new: true) do
      entry = lock.find_by(email: normalize(email)) or return false
      entry.destroy!
      true
    end
  end
end
