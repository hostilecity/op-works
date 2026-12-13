require "rails_helper"

# Every live stream re-checks its session each minute and closes when it has ended (review R71-6).
RSpec.describe ApplicationCable::SessionCheck, type: :channel do
  let(:operator) { create(:operator) }
  let(:session_and_token) { OperatorSession.start!(operator) }
  let(:run) { Run.create!(job_type: "plan", parameters: { "root" => "legacy/fleet" }, root: "legacy/fleet", **Run.starter_columns(operator)) }

  before { OperatorAllowlistEntry.allow!(operator.email) }

  it "is part of every Turbo stream, every minute" do
    expect(Turbo::StreamsChannel).to include(described_class)
    expect(Turbo::StreamsChannel.periodic_timers.map(&:last)).to include(every: 1.minute)
  end

  it "leaves a live session's stream open and closes an ended one's" do
    connection = ApplicationCable::Connection.allocate
    allow(connection).to receive(:operator_session).and_return(session_and_token.first)
    allow(connection).to receive(:close)
    channel = Turbo::StreamsChannel.new(connection, "id", signed_stream_name: Turbo::StreamsChannel.signed_stream_name([ run, :log ]))

    channel.send(:close_ended_session)
    expect(connection).not_to have_received(:close)

    session_and_token.first.update_columns(revoked_at: Time.current)
    channel.send(:close_ended_session)
    expect(connection).to have_received(:close).with(reason: "unauthorized", reconnect: false)
  end
end
