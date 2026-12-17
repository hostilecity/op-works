# A Cloudflare Access allow list (CLOUDFLARE-ACCESS-SERVICE, FR-6.9, ADR 0025): console-wide, shared by every instance
# with Cloudflare Access. Its email addresses live only here (ADR 0001's third exception): the generated files name the
# list, and the worker passes the addresses to Terraform as a sensitive variable at plan and apply. A save that changes a
# list in use takes a plan and an approval (AccessListRequest); the addresses here change only once its applies succeed.
class AccessAllowList < ApplicationRecord
  NAME = /\A[a-z][a-z0-9-]{0,39}\z/
  # An address as Cloudflare's email rule takes it, lowercase.
  EMAIL = /\A[a-z0-9.!#$%&*+\/=?^_`{|}~-]+@[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+\z/
  MAX_ADDRESSES = 100

  has_many :members, -> { order(:email) }, class_name: "AccessAllowListMember", inverse_of: :list, dependent: :delete_all

  validates :name, format: { with: NAME, message: "takes lowercase letters, digits and dashes, starting with a letter" }, uniqueness: true

  def self.normalize(address) = address.to_s.strip.downcase

  def self.valid_address?(address) = address.length <= 254 && EMAIL.match?(address)

  # { name => addresses } for the lists named, as the console has them; override puts a save's new addresses in place of
  # a list's own (the plans of an access_list change).
  def self.addresses_for(names, override: {})
    where(name: names).includes(:members).to_h { [ _1.name, _1.addresses ] }.merge(override.slice(*names))
  end

  def addresses = members.map(&:email)

  def audit_label = "Allow list #{name}"

  # Replaces the list's addresses, audited as access_list.saved with the addresses before and after (ADR 0025). The
  # caller holds the transaction.
  def save_addresses!(addresses, actor:, change: nil)
    before = addresses_now
    members.delete_all
    addresses.each { members.create!(email: _1) }
    Audit.record(actor:, action: Audit::Actions::ACCESS_LIST_SAVED, target: self, changes: { "addresses" => [ before, addresses ], "change_request" => change&.id }.compact)
  end

  private

  def addresses_now = new_record? ? [] : AccessAllowListMember.where(access_allow_list_id: id).order(:email).pluck(:email)
end
