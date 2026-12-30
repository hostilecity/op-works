# Base for every console controller. Sign-in is required by default (FR-S.3, ADR 0006, P1-ACCESS): a controller that
# must be public opts out with allow_unauthenticated_access. The allowlist is re-checked on every request, and sessions
# end after an idle timeout and an absolute timeout. Ported from Fleet Security.
class ApplicationController < ActionController::Base
  # The code dialog's script (CODE-DIALOG): before SecondFactorRequired, which answers through it.
  include AnswersScript
  # require_second_factor, for approvals and other actions that need a second factor (FR-S.2).
  include SecondFactorRequired

  # Sent with what a page asks for by itself (app/javascript/application.js), which isn't the operator's activity: a page
  # left open goes idle (owner, 2026-12-22). Only a read can say so. Leaving it off only keeps the session going, as any click does.
  PAGE_REFRESH = "X-Page-Refresh".freeze

  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern, block: -> { refuse_browser }

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  # The request id goes with every audit event this request records (P1-AUDIT), to tie an event to its log lines.
  before_action { Current.request_id = request.request_id }
  before_action :require_operator!

  helper_method :current_operator

  def self.allow_unauthenticated_access(**options)
    skip_before_action :require_operator!, **options
  end

  private

  # The page for a browser that is too old. Its style is in the page, which this answer's policy allows by its hash alone.
  def refuse_browser
    page = Rails.public_path.join("406-unsupported-browser.html").read
    style = page[%r{<style>(.*?)</style>}m, 1]
    request.content_security_policy = request.content_security_policy.dup.tap { _1.style_src(:self, "'sha256-#{Digest::SHA256.base64digest(style)}'") }
    render html: page.html_safe, layout: false, status: :not_acceptable
  end

  def current_operator = Current.operator

  def require_operator!
    Current.operator = operator_from_session
    return take_browser_zone if Current.operator
    return answer_session_ended if script_asking?

    # A page asked for while signed out (a link to a run waiting for approval) is shown after sign-in.
    session[:return_to] = request.fullpath if request.get? && safe_return_path?(request.fullpath)
    redirect_to sign_in_path
  end

  # The person's time zone, which their browser left in a cookie (app/javascript/application.js), until they have one.
  def take_browser_zone
    current_operator.take_browser_zone!(cookies.delete(:time_zone)) if current_operator.time_zone.nil? && cookies[:time_zone]
  end

  # Only a path on this site: no scheme, no host, no protocol-relative "//", and not too long.
  def safe_return_path?(path)
    path.is_a?(String) && path.length <= 512 && path.match?(%r{\A/(?![/\\])}) && !path.start_with?("/sign_in", "/auth/")
  end

  # The operator for this request's session token, or nil. Sessions live server-side (OperatorSession), so signing
  # out revokes them even if a copy of the cookie is replayed.
  def operator_from_session
    token = session[:operator_session_token] or return nil

    operator_session = OperatorSession.authenticate(token)
    unless operator_session
      reset_session
      flash[:alert] = "Your session has ended. Sign in again."
      return nil
    end

    operator_session.record_activity! unless request.headers[PAGE_REFRESH] && (request.get? || request.head?)
    Current.operator_session = operator_session
    operator_session.operator
  end

  def start_session(operator)
    end_session # a new session on sign-in, so a planted one cannot be reused, and the browser's earlier one is revoked
    _record, token = OperatorSession.start!(operator)
    session[:operator_session_token] = token
  end

  # Revokes the server-side session this cookie points to, if any, then drops the cookie's contents.
  def end_session
    token = session[:operator_session_token]
    OperatorSession.find_by(token_digest: OperatorSession.digest(token))&.revoke! if token.present?
    reset_session
  end
end
