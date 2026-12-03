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
