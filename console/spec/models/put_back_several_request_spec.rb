require "rails_helper"

# Several tenants put back by one change (bin/rails tenants:apply_main): who is in it, and where it is found again.
RSpec.describe PutBackSeveralRequest do
  let(:operator) { create(:operator) }

  before { %w[ci lab shop].each { overview_tenant!(_1) } }

  def request(*names) = described_class.new(tenants: names.map { Tenant.find_by!(key: _1) })

  it "opens one change for the tenants that can have one, and says why for the others" do
    alone = PutBackRequest.new(tenant: Tenant.find_by!(key: "lab"), unseen: true).submit!(actor: operator)
    form = request("ci", "lab", "shop")
    change = form.submit!(actor: operator)
    expect(change).to have_attributes(kind: "put_back", root: "ci", target_path: "put_back_several", title: "Put 2 tenants back as they should be", roots: %w[ci shop], files: [ { "put_back" => { "name" => nil, "tenants" => %w[ci shop] } } ])
    expect(form.refused.transform_keys(&:key)).to eq("lab" => "It is being put back.")
    expect(ChangeRequest.putting_back("lab")).to eq([ alone ])
    expect(ChangeRequest.putting_back("shop")).to eq([ change ])
    expect(PutBackRequest.new(tenant: Tenant.find_by!(key: "shop"), unseen: true).stop).to have_attributes(message: "It is being put back.", change:)
    expect(ChangeRequest.open_on([ "shop" ])).to eq([ change ])
    expect(request("shop").submit!(actor: operator)).to be_nil
  end

  it "is a plain Put it back for one" do
    expect(request("shop").submit!(actor: operator)).to have_attributes(title: "Put shop back as it should be", target_path: "put_back/shop", files: [ { "put_back" => { "name" => nil } } ])
  end

  it "says so when there is none" do
    form = request
    expect(form.submit!(actor: operator)).to be_nil
    expect(form.errors.full_messages).to eq([ "There is no tenant to put back." ])
  end

  it "is in each tenant's Activity but a left out one's, and puts right what waits for one" do
    change = request("ci", "lab", "shop").submit!(actor: operator)
    change.put_back_found!(left_out: { "lab" => "It couldn't be planned." }, as_is: [])
    expect(%w[ci lab shop].select { ChangeRequest.for_tenant(_1, []).exists?(change.id) }).to eq(%w[ci shop])
    waits = ChangeRequest.new(put_back_root: "shop", updated_at: 1.hour.ago)
    expect(PutBackFirst.done?(waits)).to be(false)
    change.update!(state: "applied")
    expect(PutBackFirst.done?(waits)).to be(true)
    expect(PutBackFirst.done?(ChangeRequest.new(put_back_root: "lab", updated_at: 1.hour.ago))).to be(false)
    expect(ChangePage.new(change)).to have_attributes(tenant: nil, tenants: %w[ci shop])
  end

  it "takes no other form of it" do
    change = request("ci", "shop").submit!(actor: operator)
    [ { "tenants" => [] }, { "tenants" => %w[ci ci] }, { "tenants" => "ci" }, { "tenants" => %w[ci ../x] }, { "tenants" => %w[ci], "left_out" => { "shop" => "x" } }, { "tenants" => %w[ci], "name" => "ci-1" }, { "tenants" => %w[ci], "more" => 1 } ].each do |values|
      change.files = [ { "put_back" => { "name" => nil }.merge(values) } ]
      expect(change).not_to be_valid, values.to_s
    end
    expect(ChangeRequest.new(root: "ci", kind: "put_back", title: "x", files: [ { "put_back" => { "name" => nil, "tenants" => %w[ci gone] } } ], **ChangeRequest.requested_by(operator))).not_to be_valid
  end
end
