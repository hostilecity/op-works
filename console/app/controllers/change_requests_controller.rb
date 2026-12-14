# A change's page (P2-APPROVE-APPLY, FR-S.2; mockup run.html, "Plan and approval"): its plan, generated files and pull
# request, approved with a fresh second factor or rejected. Approving starts the apply run, which merges and applies
# only the approved plan from main (Runs::ApplyJob).
#
# A move (TENANT-MOVE, mockup instance-move-run.html) shows its steps and held roots here, and its ways on: Resume (a
# second factor), Revert (a change of its own, approved like any), Abandon (a second factor and the VM's name typed) and,
# once done, its tidy change, which the owner approves without a second factor (owner, 2026-12-13).
class ChangeRequestsController < ApplicationController
  include ConfirmsName

  before_action -> { @change = ChangeRequest.find(params[:id]) }
  # Before the second factor, so a missed box doesn't spend the code (review R91-6). approve! checks it again.
  before_action :refuse_without_power_off, only: :approve
  before_action :refuse_rechecked, only: :approve
  require_second_factor "approve", fresh: true, only: :approve, unless: -> { @change.kind == "tidy" }
  require_second_factor "resume_move", fresh: true, only: :resume
  before_action :refuse_unconfirmed_abandon, only: :abandon
  require_second_factor "abandon_move", fresh: true, only: :abandon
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

  # A move's ways on (MoveChange): each says whether it started.
  def resume
    notice = @change.resume!(actor: Current.operator) ? "Resuming from step #{@change.move_step_number}. The worker re-plans what's left and applies it." : "Only a merged move that stopped can be resumed."
    redirect_to change_request_path(@change), notice:
  end

  def revert
    revert = @change.revert!(actor: Current.operator)
    return redirect_to(change_request_path(@change), alert: "Revert is offered only after a failed step 1 whose target state holds nothing of the VM.") unless revert

    redirect_to change_request_path(revert), notice: "Reverting move ##{@change.id}. The worker opens the pull request and plans its three roots, which must show no changes."
  rescue ChangeRequest::Held, ActiveRecord::RecordInvalid => e
    redirect_to change_request_path(@change), alert: "Nothing was proposed: #{e.message}"
  end

  def abandon
    run = @change.abandon!(actor: Current.operator)
    return redirect_to(change_request_path(@change), alert: "Abandon is offered only after a failed step 1, before a revert.") unless run

    redirect_to run_path(run), notice: "Abandoning move ##{@change.id}'s import: the worker removes exactly its addresses from #{@change.target_label}'s state."
  end

  # The tidy change again, after proposing it failed when the move finished.
  def tidy
    return redirect_to(change_request_path(@change), alert: "Only a move that's done and has no tidy change takes one.") unless @change.tidy_due?

    tidy = @change.propose_tidy!(actor: Current.operator)
    redirect_to change_request_path(tidy), notice: "Tidying move ##{@change.id}. Approve it once both plans show no changes."
  rescue ChangeRequest::Held, ActiveRecord::RecordInvalid => e
    redirect_to change_request_path(@change), alert: "Nothing was proposed: #{e.message}"
  end

  def plan_again
    notice = @change.plan_again!(actor: Current.operator) ? "Planning main again. The new plan will wait for your approval." : "Only a merged change whose apply failed can be planned again."
    redirect_to change_request_path(@change), notice:
  end

  private

  # A move and a legacy tenant's deletion are checked again at approval (ADR 0023 points 3 and 5): the reason, and
  # nothing approved. approve! checks a deletion once more under the request lock.
  def refuse_rechecked
    reason = @change.move_refusal || (@change.root_deletion_refusal if @change.waiting_for_approval?) or return
    redirect_to change_request_path(@change), alert: "Nothing was approved: #{reason}"
  end

  def refuse_unconfirmed_abandon
    refuse_unconfirmed_name(@change.instance_name, action: :show) unless name_confirmed?(@change.instance_name)
  end

  def refuse_without_power_off
    return unless @change.needs_power_off && params[:power_off] != "1"

    redirect_to change_request_path(@change), alert: "Nothing was approved: confirm that the VM may be powered off for this change."
  end
end
