require "rails_helper"

# Live updates are for signed-in operators only (P1-RUNS): the cable connection checks the same server-side session as
# every page.
RSpec.describe ApplicationCable::Connection, type: :channel do
  let(:operator) { create(:operator) }
  let(:session_key) { Rails.application.config.session_options.fetch(:key) }

  # The session cookie as the app writes it: the session hash, encrypted. (A bare hash would be read as cookie options.)
  def connect_with(session)
    cookies.encrypted[session_key] = { value: session }
    connect "/cable"
  end

  before { OperatorAllowlistEntry.allow!(operator.email) }

  it "connects a live session of an allowlisted operator" do
    _, token = OperatorSession.start!(operator)
    connect_with("operator_session_token" => token)
    expect(connection.current_operator).to eq(operator)
    expect(connection.operator_session).to eq(OperatorSession.authenticate(token))
  end

  describe "a connection that outlives its session (review R71-6)" do
    let!(:session_and_token) { OperatorSession.start!(operator) }
    let(:record) { session_and_token.first }
    let(:internal) { "action_cable/#{record.to_gid_param}" }

    it "is closed at once when the session is signed out" do
      expect { record.revoke! }.to have_broadcasted_to(internal).with(type: "disconnect", reconnect: false)
      expect { record.revoke! }.not_to have_broadcasted_to(internal) # already ended
    end

    it "is closed at once when the operator is removed from the allowlist, once that commits" do
      ended = OperatorSession.start!(create(:operator, email: operator.email)).first.tap(&:revoke!)
      expect { OperatorAllowlistEntry.disallow!(operator.email) }
        .to have_broadcasted_to(internal).with(type: "disconnect", reconnect: false)
        .and(not_to_broadcast("action_cable/#{ended.to_gid_param}"))
    end

    def not_to_broadcast(stream) = have_broadcasted_to(stream).exactly(0).times

    it "knows whether its session still holds, re-read each time" do
      connect_with("operator_session_token" => session_and_token.last)
      expect(connection.session_live?).to be(true)
      record.update_columns(last_seen_at: 2.days.ago)
      expect(connection.session_live?).to be(false)
    end
  end

  it "refuses no cookie, a cookie without a session, a wrong token, a revoked or expired session, and a removed operator" do
    expect { connect "/cable" }.to have_rejected_connection
    expect { connect_with({}) }.to have_rejected_connection
    expect { connect_with("operator_session_token" => "forged") }.to have_rejected_connection
    expect { connect_with("operator_session_token" => [ "not", "a", "string" ]) }.to have_rejected_connection

    revoked, token = OperatorSession.start!(operator)
    revoked.revoke!
    expect { connect_with("operator_session_token" => token) }.to have_rejected_connection

    _, token = OperatorSession.start!(operator, now: 3.days.ago)
    expect { connect_with("operator_session_token" => token) }.to have_rejected_connection

    _, token = OperatorSession.start!(operator)
    OperatorAllowlistEntry.disallow!(operator.email)
    expect { connect_with("operator_session_token" => token) }.to have_rejected_connection
  end

  it "refuses a cookie that was not encrypted by the app" do
    _, token = OperatorSession.start!(operator)
    cookies[session_key] = { "operator_session_token" => token }.to_json
    expect { connect "/cable" }.to have_rejected_connection
  end
end
