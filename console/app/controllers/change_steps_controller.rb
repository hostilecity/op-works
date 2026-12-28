# One step's log on its change's page (CHANGE-STEPS, FR-S.6): the lines of its run's log that are its own, the newest as a
# run's page shows them. Read-only.
class ChangeStepsController < ApplicationController
  def show
    @change = ChangeRequest.find(params[:change_request_id])
    steps = ChangeSteps.new(@change)
    @step = steps.find(params[:id])
    raise ActiveRecord::RecordNotFound unless @step&.run && @step.lines

    lines = @step.run.log_lines.where(position: @step.lines)
    @lines = lines.reorder(position: :desc).limit(RunsController::LOG_TAIL).to_a.reverse
    @hidden_lines = @lines.any? ? @lines.first.position - @step.lines.begin : 0
    @line = @step.run.why&.line&.then { |at| at if @lines.any? { _1.position == at } } # opens where it says why it failed
    @later_lines = steps.lines_after(@step)
  end
end
