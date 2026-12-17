# One email address on a Cloudflare Access allow list (ADR 0025): the console's database only, never git.
class AccessAllowListMember < ApplicationRecord
  belongs_to :list, class_name: "AccessAllowList", foreign_key: :access_allow_list_id, inverse_of: :members

  validates :email, presence: true, uniqueness: { scope: :access_allow_list_id }
end
