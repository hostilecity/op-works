# A change's page (P2-APPROVE-APPLY, FR-S.2; mockup run.html, "Plan and approval"): its plan, generated files and pull
# request, approved with a fresh second factor or rejected. Approving starts the apply run, which merges and applies
# only the approved plan from main (Runs::ApplyJob).
class ChangeRequestsController < ApplicationController
  before_action -> { @change = ChangeRequest.find(params[:id]) }
  # Before the second factor, so a missed box doesn't spend the code (review R91-6). approve! checks it again.
  before_action :refuse_without_power_off, only: :approve
  require_second_factor "approve", fresh: true, only: :approve
  before_action -> { response.headers["Cache-Control"] = "no-store" }

  def show; end

  def approve
    plan_hash = params[:plan_hash].is_a?(String) ? params[:plan_hash] : nil
    if @change.approve!(actor: Current.operator, plan_hash:, power_off: params[:power_off] == "1")
      redirect_to change_request_path(@change), notice: "Approved. The worker merges the pull request and applies the merged commit."
    else
      redirect_to change_request_path(@change), alert: "Nothing was approved: the plan on this page is no longer the one waiting. Review the current plan."
    end
  end

  def reject
    notice = @change.reject!(actor: Current.operator) ? "Rejected. The pull request stays open on GitHub for you to close." : "Only a change waiting for approval can be rejected."
    redirect_to change_request_path(@change), notice:
  end

  # A new fleet-cmdb token (ADR 0015): the worker pre-registers the host again, or asks for a new token for the host
  # the console pre-registered, then plans the change again for approval.
  def request_token
    notice = if @change.request_token!(actor: Current.operator)
      "Asking fleet-cmdb for a new token. The change is then planned again; the new plan will wait for your approval."
    else
      "This change doesn't take a new token, or another change for its VM has started since."
    end
    redirect_to change_request_path(@change), notice:
  end

  # Retires an applied retire's host in fleet-cmdb again, after that failed or fleet-cmdb wasn't set up, while no instance
  # or change has the name again (ADR 0015, review R107-B1).
  def retire_fleet_host
    notice = @change.retire_fleet_host!(actor: Current.operator, again: true) ? "Retiring the host in fleet-cmdb." : "Nothing was started: this page says where its fleet-cmdb host stands."
    redirect_to change_request_path(@change), notice:
  end

  def plan_again
    notice = @change.plan_again!(actor: Current.operator) ? "Planning main again. The new plan will wait for your approval." : "Only a merged change whose apply failed can be planned again."
    redirect_to change_request_path(@change), notice:
  end

  private

  def refuse_without_power_off
    return unless @change.needs_power_off && params[:power_off] != "1"

    redirect_to change_request_path(@change), alert: "Nothing was approved: confirm that the VM may be powered off for this change."
  end
end
