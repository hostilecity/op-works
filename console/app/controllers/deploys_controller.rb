# The deploy calls these (P1-DEPLOY, DEC-11): a step of the workflow, then .kamal/hooks/pre-deploy, pause runs before
# Kamal boots the new worker; post-deploy (and a failed deploy's clean-up) resumes them. Called on the origin over the
# LAN, not through Access, with a bearer token (DEPLOY_TOKEN, a web secret and a GitHub environment secret); there is no
# session.
# Without DEPLOY_TOKEN the routes don't exist (404).
class DeploysController < ApplicationController
  allow_unauthenticated_access
  skip_forgery_protection # no cookies are read: the bearer token is the credential
  rate_limit to: 30, within: 1.minute # before the token check, so failed attempts count too (review R74-15)
  before_action :require_deploy_token!

  # 409 while an apply, image build or restore is running: the deploy asks again for a while (bin/deploy-pause), then
  # fails, to be run again later. The audit log has a wait's first and last refusal, not those asked for with again, and
  # a deploy's pause once, though the workflow and Kamal's hook each ask for it.
  def pause
    revision = params[:revision].to_s[/\A[0-9a-f]{7,64}\z/]
    result = DeployPause.transaction do
      held = DeployPause.current
      DeployPause.pause!(revision:).tap do |outcome|
        next if outcome.paused ? held && revision && held.revision == revision : params[:again].present?

        Audit.record(actor: Audit::SYSTEM, action: outcome.paused ? Audit::Actions::DEPLOY_PAUSED : Audit::Actions::DEPLOY_REFUSED,
                     target_label: "deploy #{revision || 'unknown'}",
                     changes: { "revision" => revision, "busy_runs" => outcome.busy.map(&:id) }.compact_blank)
      end
    end
    return render(json: status_body, status: :ok) if result.paused

    render json: status_body.merge(error: "a run that changes infrastructure is running", busy_runs: result.busy.map { { id: _1.id, job_type: _1.job_type } }),
           status: :conflict
  end

  def resume
    DeployPause.transaction do
      Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::DEPLOY_RESUMED, target_label: "deploy") if DeployPause.resume!
    end
    render json: status_body
  end

  def status = render(json: status_body)

  private

  def require_deploy_token!
    expected = ENV["DEPLOY_TOKEN"].to_s
    raise ActionController::RoutingError, "Not Found" if expected.length < 32

    scheme, given = request.authorization.to_s.split(" ", 2)
    head :unauthorized unless scheme == "Bearer" && ActiveSupport::SecurityUtils.secure_compare(given.to_s, expected)
  end

  def status_body
    pause = DeployPause.current
    { paused: pause.present?, since: pause&.paused_at&.utc&.iso8601, revision: pause&.revision,
      running: Run.where(state: "running").group(:job_type).count }
  end
end
