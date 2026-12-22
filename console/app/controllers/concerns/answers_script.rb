# What the code dialog's script gets (CODE-DIALOG; app/javascript/controllers/second_factor_controller.js). It posts a
# form as it is, with a header, and shows or follows the answer. The header changes only an answer's form, never a check:
#
#   a refused code      JSON, from SecondFactorRequired
#   a redirect          200 with { location: } (a script can't read a redirect's), its flash kept for that page
#   the session ended   401 with { ended: true }: by time, or by a sign-out in another tab, whose new cookie fails the
#                       CSRF check before the session is looked at
#   a page              as it is: a refused form (422), or the new recovery codes
#
# Every answer carries the header back, so a proxy's page is never taken for the console's.
module AnswersScript
  extend ActiveSupport::Concern

  HEADER = "X-Second-Factor".freeze

  included do
    prepend_before_action { response.headers[HEADER] = "answer" if script_asking? }
    rescue_from(ActionController::InvalidAuthenticityToken) { |error| script_asking? ? answer_session_ended : raise(error) }
  end

  def redirect_to(...)
    super
    return unless script_asking?

    location = response.location
    response.headers.delete("Location")
    self.status = :ok
    self.content_type = "application/json"
    self.response_body = { location: }.to_json
  end

  private

  def script_asking? = request.headers[HEADER] == "ask"

  def answer_session_ended
    response.headers["Cache-Control"] = "no-store"
    render json: { ended: true }, status: :unauthorized
  end
end
