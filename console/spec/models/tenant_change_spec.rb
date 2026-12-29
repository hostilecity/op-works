require "rails_helper"

# A change of a tenant goes on only while the tenant still points to it (TenantChange).
RSpec.describe TenantChange do
  let(:operator) { create(:operator) }
  let(:shop) { new_tenant!("shop", posture: "protected", root_written: true) }

  def change(step, **more)
    files = step == "root" ? [ { "tenant_root" => { "tenant" => "shop" } } ] : [ { "tenants" => { "tenant" => "shop", "step" => step, "entries" => [] } } ]
    ChangeRequest.new(kind: "tenant", root: "network", title: "x", state: "failed", files:, target_path: "x", **ChangeRequest.requested_by(operator), **more).tap { _1.save!(validate: false) }
  end

  it "asks each step's own" do
    { "create" => :change_request, "root" => :root_change_request, "assign" => :assign_change_request }.each do |step, name|
      made = change(step)
      expect(made.passed_on?).to be(true)
      shop.update!(name => made)
      expect(made.passed_on?).to be(false)
    end
    going = change("drop")
    shop.update!(delete_change_request: going)
    expect(going.passed_on?).to be(true)
    shop.update!(state: "deleting")
    expect(going.passed_on?).to be(false)
    expect(change("create", merge_sha: "c" * 40).passed_on?).to be(false) # main has it
    shop.destroy!
    expect(going.reload.passed_on?).to be(true)
  end

  it "takes the place of rules that stopped, and waits for those that may be merged" do
    shop.update!(interface_identifier: "opt9", state: "creating")
    first = shop.propose_assigned!(actor: operator)
    first.update_columns(state: "failed", pr_number: 42, replan_head_sha: "a" * 40)
    shop.reload
    expect(shop.rules_refusal).to be_nil
    second = shop.propose_assigned!(actor: operator)
    expect([ first.reload.state, second.id == first.id ]).to eq([ "superseded", false ])
    second.update_columns(state: "failed", pr_number: 43, approved_at: Time.current)
    expect(shop.reload.rules_refusal).to eq("Change ##{second.id} comes first.")
  end
end
