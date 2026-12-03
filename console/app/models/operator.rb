# A dashboard operator, keyed by Google account (FR-S.3, ADR 0006). Records are created on first sign-in by an
# allowlisted, verified Google email; there is no other way to create one and no password anywhere.
class Operator < ApplicationRecord
  has_many :operator_sessions, dependent: :delete_all
  has_one :second_factor, dependent: :destroy

  # Uniqueness is the database's unique index, so OperatorSignIn's create_or_find_by can resolve races.
  validates :google_uid, presence: true
  validates :email, presence: true, length: { maximum: 254 }

  # The operator with this email who signed in last. One email can belong to two Google accounts over time (an account
  # deleted and made again gets a new subject id), so lookups by email pick the current one, never an arbitrary row.
  def self.latest_for_email(email)
    where(email: OperatorAllowlistEntry.normalize(email)).order(arel_table[:last_signed_in_at].desc.nulls_last, id: :desc).first
  end

  def allowlisted? = OperatorAllowlistEntry.allowed?(email)

  # What the audit log calls this operator.
  def audit_label = email

  def display_name = name.presence || email
end
