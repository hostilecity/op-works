# A change's page (P2-APPROVE-APPLY, CHANGE-PAGE, FR-S.2; mockups change-*.html): what changes, its plan, files and pull
# request, approved with a second factor or rejected. Approving starts the apply run, which merges and applies
# only the approved plan from main (Runs::ApplyJob).
#
# A move (TENANT-MOVE, mockup change-move.html) shows its steps and held roots here, and its ways on: Resume (a
# second factor), Revert (a change of its own, approved like any), Abandon (a second factor and the VM's name typed) and,
# once done, its tidy change, which the owner approves without a second factor (owner, 2026-12-13).
#
# Every action here that starts a run lands on its change's page, which follows the run's steps live, each with its log
# (CHANGE-STEPS; until then, on the run's page). Abandon has no steps, so it lands on its run's.
class ChangeRequestsController < ApplicationController
  include ConfirmsName

  OTHER_PLAN = "Something changed since you opened this page. Check it and approve again.".freeze

  before_action -> { @change = ChangeRequest.find(params[:id]) }
  # A legacy kind's row (the fleet agent version changes before 2026-12-17) is history: its page only, no action.
  before_action :refuse_legacy, except: :show
  # Before the second factor, so none of these spends a code (review R91-6; CODE-DIALOG). approve! checks each again.
  before_action :refuse_other_plan, only: :approve
  before_action :refuse_without_power_off, only: :approve
  before_action :refuse_rechecked, only: :approve
  require_second_factor "approve", only: :approve, unless: -> { @change.kind == "tidy" }, words: -> { "approve #{ChangeTitle.new(@change).now}" }, button: "Approve",
                        back: -> { change_request_path(@change) }, carry: %i[plan_hash power_off]
  require_second_factor "resume_move", only: :resume, words: -> { "resume the move of #{@change.instance_name}" }, button: "Resume", back: -> { change_request_path(@change) }
  before_action :refuse_unconfirmed_abandon, only: :abandon
  require_second_factor "abandon_move", only: :abandon, words: -> { "abandon the move of #{@change.instance_name}" }, button: "Abandon",
                        back: -> { change_request_path(@change) }, carry: [ ConfirmsName::PARAM ]
  before_action -> { response.headers["Cache-Control"] = "no-store" }

  def show; end

  def approve
    if @change.approve!(actor: Current.operator, plan_hash: params[:plan_hash], power_off: params[:power_off] == "1")
      return redirect_to(change_request_path(@change), notice: "Approved. #{ChangeTitle.new(@change).doing}.") if @change.puts_back?

      redirect_to change_request_path(@change), notice: @change.checks_main? ? "Approved. The worker applies main with Ansible." : "Approved. The worker merges the pull request and applies the merged commit."
    else
      redirect_to change_request_path(@change), alert: OTHER_PLAN
    end
  end

  def reject
    notice = if @change.reject!(actor: Current.operator)
      next_words = "Rejecting: a worker run closes its pull request on GitHub first." if @change.rejecting?
      next_words || (@change.pr_number && !@change.merged? ? "Rejected. A worker run closes its pull request on GitHub." : "Rejected.")
    else
      "Only a change waiting for approval, or whose apply is waiting before the merge, can be rejected. If its apply was looking at CI just now, try again."
    end
    redirect_to change_request_path(@change), notice:
  end

  # A failed change with nothing left to try again, read: it no longer needs anyone.
  def dismiss
    @change.dismiss!(actor: Current.operator)
    redirect_to change_request_path(@change)
  end

  # Retires an applied retire's host in fleet-cmdb again, after that failed or fleet-cmdb wasn't set up, while no instance
  # or change has the name again (ADR 0015, review R107-B1); or an applied Remove of the fleet agent's, while the VM still
  # has that host (FLEET-AGENT-SERVICE).
  def retire_fleet_host
    notice = @change.retire_fleet_host!(actor: Current.operator, again: true) ? "Retiring the host in fleet-cmdb." : "Nothing was started: this page says where its fleet-cmdb host stands."
    redirect_to change_request_path(@change), notice:
  end

  # What is left of a rename once every plan of it is applied (RenameChange#retry_rename!), without a new
  # approval.
  def retry_rename
    refusal = @change.rename_retry_refusal if @change.rename_left?
    return redirect_to(change_request_path(@change), notice: "Trying again.") if @change.retry_rename!(actor: Current.operator)

    redirect_to change_request_path(@change), alert: "Nothing was started. #{refusal || 'This page says where the rename stands.'}"
  end

  # A move's ways on (MoveChange): each says whether it started.
  def resume
    return redirect_to(change_request_path(@change), notice: "Only a merged move that stopped can be resumed.") unless @change.resume!(actor: Current.operator)

    redirect_to change_request_path(@change), notice: "Resuming from step #{@change.move_step_number}. The worker re-plans what's left and applies it."
  end

  def revert
    revert = @change.revert!(actor: Current.operator)
    return redirect_to(change_request_path(@change), alert: "Revert is offered only after a failed step 1 whose target state holds nothing of the instance.") unless revert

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

  def power_checked
    notice = if @change.power_checked!(actor: Current.operator)
      "Noted: the console no longer powers #{@change.instance_name} on for this change."
    else
      "There was nothing to confirm."
    end
    redirect_to change_request_path(@change), notice:
  end

  def plan_again
    replan = @change.replan? || (@change.recheck? && !@change.merged? && !@change.checks_main?)
    if @change.replan? && (taken = HostnameUse.refusal(@change))
      return redirect_to(change_request_path(@change), alert: "Nothing was planned: #{taken}. Reject this change, then ask for it with another name.")
    end
    return redirect_to(change_request_path(@change), notice: "Only a failed change that offers Plan again can be planned again, once no later change of its file is open.") unless @change.plan_again!(actor: Current.operator)

    what = replan ? [ "pull request ##{@change.pr_number}", ("the change" unless @change.pr_number) ].compact.last : "main"
    redirect_to change_request_path(@change), notice: "Planning #{what} again. The new plan will wait for your approval."
  end

  private

  # Another plan waits now, or none: the approval binds to the one the page showed.
  def refuse_other_plan
    redirect_to change_request_path(@change), alert: OTHER_PLAN unless @change.waiting_with?(params[:plan_hash])
  end

  # What may have changed since the plan: a volume in use, what a rebuild loses, and a move's, a rename's or a legacy tenant's own
  # refusals (ADR 0023 points 3 and 5). The reason, and nothing approved. approve! checks a deletion once more under the request lock.
  def refuse_rechecked
    reason = @change.volume_in_use || @change.rebuild_unconfirmed || @change.move_refusal || (@change.rename_refusal if @change.waiting_for_approval?) || (@change.root_deletion_refusal if @change.waiting_for_approval?) || @change.unreached_check || @change.put_back_refusal || @change.system_refusal or return
    redirect_to change_request_path(@change), alert: "Nothing was approved: #{reason}"
  end

  def refuse_legacy
    return unless @change.legacy?

    redirect_to change_request_path(@change), alert: "Nothing was done: change ##{@change.id} is a fleet agent version change kept for history. " \
                                                     "The release is now chosen when the agent is installed."
  end

  def refuse_unconfirmed_abandon
    refuse_unconfirmed_name(@change.instance_name, action: :show) unless name_confirmed?(@change.instance_name)
  end

  def refuse_without_power_off
    return unless @change.needs_power_off && params[:power_off] != "1"

    redirect_to change_request_path(@change), alert: "Nothing was approved: confirm that the instance may be powered off for this change."
  end
end
