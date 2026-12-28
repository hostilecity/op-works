# A tenant's deploy key (SSH-KEYS; mockups keys-review*.html, keys-tenant.html), on Request instance's Review and on the tenant's
# Settings. The browser makes the pair and sends the public half (JSON), or it is pasted (a form, for a browser that can't).
# The private half is never here. No code is asked for: the approval of the first instance it goes on shows it, and asks.
class DeployKeysController < ApplicationController
  before_action -> { response.headers["Cache-Control"] = "no-store" }
  before_action :load_tenant

  def create
    key = SshKey.make!(tenant: @tenant, public_key: params[:public_key], fingerprint: params[:fingerprint].presence&.to_s, replaces: params[:replaces].presence&.to_s, actor: Current.operator)
    respond_to do |format|
      format.json { render json: { fingerprint: key.fingerprint }, status: :created }
      format.html { redirect_to back, notice: "Saved #{@tenant.name}'s deploy key." }
    end
  rescue SshKey::Refused => e
    respond_to do |format|
      format.json { render json: { error: e.message }, status: :unprocessable_content }
      format.html { redirect_to back, alert: e.message }
    end
  end

  def not_needed
    SshKey.not_needed!(tenant: @tenant, actor: Current.operator)
    redirect_to back
  end

  private

  def load_tenant
    @tenant = Tenant.current.networked.find_by(key: params[:name]) or raise ActionController::RoutingError, "no new tenant #{params[:name].to_s.first(64)}"
  end

  # The page it was pressed on: the operator's own request, or the tenant's Settings.
  def back
    draft = InstanceDraft.find_by(id: params[:draft].to_s, operator: Current.operator) if params[:draft].present?
    draft ? vm_request_step_path(draft, "review") : tenant_path(@tenant.name, tab: "settings", anchor: "deploy_key")
  end
end
