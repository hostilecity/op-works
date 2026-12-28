require "rails_helper"

# How a service's card says to go on after why its install failed (FAILURE-WHY): by what the card offers.
RSpec.describe WhyHelper, type: :helper do
  it "names the way on that the card has" do
    run = Run.new(id: 7, state: "failed", job_type: "service_apply", root: "shop", cause: { "kind" => "updating", "instance" => "db-1" })
    card = ServiceMarketplace::Card.new(entry: ServiceCatalog.new(Rails.root.join("..")).fetch("docker"), state: :failed, run:)
    { { retry_install?: true } => "Press Retry", { check_and_approve?: true } => "Check and approve", {} => "Try again on its change", { check_change: Object.new } => "Review its change" }.each do |has, again|
      marketplace = instance_double(ServiceMarketplace, retry_install?: false, check_and_approve?: false, check_change: nil, **has)
      expect(helper.service_failure_words(card, marketplace)).to eq("db-1 is installing updates. #{again} in a few minutes.")
    end
  end
end
