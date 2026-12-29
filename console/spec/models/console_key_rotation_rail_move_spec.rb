require "rails_helper"

# The console's key is rotated while an instance moves between its tenant's rails (SSH-KEYS, RAILS-MOVE), and the other way round.
RSpec.describe "A rotation of the console's key beside a move between rails" do
  let(:operator) { create(:operator) }
  let(:web) { Instance.current.find_by!(name: "web-1") }
  let(:old) { console_key }
  let(:new) { console_key(:second) }

  before do
    OperatorAllowlistEntry.create!(email: operator.email)
    rail_move_tenant!
    vm_access!
    SshKey.transaction { SshKey.addable! && SshKey.taken!([]) }
    has!(old)
  end

  def has!(*keys) = Instance.current.update_all(console_key: old, ssh_keys: keys.map { { "name" => "x", "fingerprint" => _1 } }, ssh_keys_read_at: Time.current)

  def move = RailMoveRequest.new(instance: web, rail: "private")

  # Merged, and stopped before it was done: it holds its tenant and the network.
  def stopped_move!
    move.submit!(actor: operator).tap do |change|
      change.update_columns(state: "failed", merge_sha: "c" * 40, merged_at: Time.current, move_step: "forgotten")
      RootHold.take!(change, %w[shop network])
    end
  end

  def rotation!(state, **) = ConsoleKeyRotation.create!(state:, old_public_key: public_key, old_fingerprint: old, new_public_key: public_key(:second), new_fingerprint: new, approved_by_id: operator.id, old_box: "old",
                                                      new_box: CredentialBox.seal("new", context: "integration:vm_access"), confirmed: Instance.pluck(:id), **)

  def switched! = Integration.for("vm_access").update!(check_results: [ { "ok" => true, "text" => "Its public key: #{public_key(:second)}" } ])

  it "isn't begun while a stopped move holds the network" do
    allow(ConsoleKeyRotation).to receive(:refusal)
    stopped = stopped_move!
    expect { ConsoleKeyRotation.start!(actor: operator) }.to raise_error(SshKey::Refused, /is held by move ##{stopped.id} \(web-1\): resume or finish it first/)
    expect([ ConsoleKeyRotation.count, ChangeRequest.where(kind: "ssh_key").count ]).to eq([ 0, 0 ])
  end

  it "keeps the old key while the move is stopped, says what it waits for, and goes on by itself once it is done" do
    stopped = stopped_move!
    has!(old, new)
    switched!
    rotation = rotation!("clearing")
    ConsoleKeyRotation.go_on!
    expect(rotation.reload).to have_attributes(state: "clearing", old_box: "old", removal_change_id: nil, note: /is held by move ##{stopped.id} \(web-1\): resume or finish it first/)
    stopped.update_columns(state: "applied")
    RootHold.release!(stopped)
    ConsoleKeyRotation.go_on!
    expect(rotation.reload.removal_change_id).to be_nil # tried again within the hour
    travel 61.minutes
    ConsoleKeyRotation.go_on!
    expect(rotation.reload).to have_attributes(removal_change: be_proposing, note: nil, next_try_at: nil)
  end

  it "waits for an instance whose move was stopped before it is reached again, and switches to nothing meanwhile" do
    stopped_move!
    has!(old, new)
    web.update!(ssh_keys: [ { "fingerprint" => old } ], ssh_keys_note: "Can't reach web-1")
    rotation = rotation!("putting")
    expect([ rotation.unconfirmed, rotation.without ]).to eq([ [ web ], [ web ] ])
    expect { rotation.switch!(results: [ { "ok" => true, "text" => "yes" } ]) }.to raise_error(Runs::Failure, /web-1 hasn't let the new key in yet/)
    expect(Integrations::InstanceAccess.current).to eq(old)
  end

  it "has a move that is asked for wait only while one of its changes is open, and the moved instance keeps what it had" do
    rotation = rotation!("putting")
    expect(move.blocked).to be_nil
    has!(old, new)
    switched!
    rotation.update!(state: "clearing")
    ConsoleKeyRotation.go_on!
    removal = rotation.reload.removal_change
    expect(move.blocked.message).to eq("Change ##{removal.id} is open on shop: finish it first.")
    expect(move.submit!(actor: operator)).to be_nil
    removal.update_columns(state: "applied")
    asked = move.submit!(actor: operator)
    expect(asked).to be_proposing
    web.update!(rail: "private", ipv4: "10.29.192.3")
    expect([ rotation.unconfirmed, rotation.holding.map(&:name) ]).to eq([ [], %w[db-1 web-1] ])
  end

  it "takes no key off by a change that opens beside a move that waits for its approval" do
    asked = move.submit!(actor: operator)
    has!(old, new)
    switched!
    rotation = rotation!("clearing")
    ConsoleKeyRotation.go_on!
    expect(rotation.reload.removal_change).to be_proposing
    expect(asked.reload.rail_move_refusal).to include("Change ##{rotation.removal_change_id} is open") # which goes first
  end
end
