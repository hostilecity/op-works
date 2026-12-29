# Put several tenants back under one approval: what a merged change to a Terraform module that they all use still has to do on each
# (bin/rails tenants:apply_main; DNS-TTL). One change with no file, as Put it back's (PutBackRequest). A tenant that can't have one
# now is left out with the reason, and so is one that can't be planned (Runs::SeveralPlans): none holds up the rest.
class PutBackSeveralRequest
  include ActiveModel::Model

  validate { errors.add(:base, "There is no tenant to put back.") if tenants.empty? }

  # tenants: current ones.
  def initialize(tenants:)
    @wanted = tenants
    super()
  end

  # Those the change is for.
  def tenants = @wanted.reject { refused.key?(_1) }

  # { tenant => why it can't be put back now }.
  def refused = (@refused ||= @wanted.index_with { PutBackRequest.new(tenant: _1, unseen: true).stop }.compact.transform_values(&:message))

  def submit!(actor:)
    RequestLock.hold(self) do
      one = tenants.first if tenants.one?
      title = one ? "Put #{one.name} back as it should be" : self.class.title(tenants.size)
      ChangeRequest.propose!(root: tenants.first.key, kind: "put_back", title:, files: [ { "put_back" => { "name" => nil, **(one ? {} : { "tenants" => tenants.map(&:key) }) } } ], actor:)
    end
  end

  def self.title(count) = "Put #{count} tenants back as they should be"

  private

  def reset_checks = @refused = nil
end
