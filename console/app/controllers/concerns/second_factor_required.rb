# The step-up check for actions that need a second factor (FR-S.2, ADR 0006; CODE-DIALOG): every approval, and the actions
# SecondFactors lists. Enforced on the server for every request to the action, so a forged POST that skips the page is
# refused the same way as one from it.
#
#   class ApprovalsController < ApplicationController
#     require_second_factor "approve", only: :create, words: -> { "approve #{@change.title}" }, button: "Approve",
#                           back: -> { change_path(@change) }, carry: %i[plan_hash]
#   end
#
# The action's form has no code box: it is marked data-second-factor (second_factor_form), and the dialog's script posts it
# to the action, first without a code. The purpose decides whether a code is needed (SecondFactors::ALWAYS_ASKED). If one
# is, nothing is done and the answer says so: as JSON for the script, else as a page with a code box that posts to the same
# action again (second_factors/refused), 403, or 429 when locked.
#
#   words   what the code is for, after "Enter your code to", from the server's own records
#   button  the action's button on that page; back is where its Cancel goes
#   carry   the only fields that page posts again, as params.permit takes them. A field left out is not carried
#   secrets the form's secret fields, [{ name:, label:, area: }]. Never sent back: one that was typed is typed again there
module SecondFactorRequired
  extend ActiveSupport::Concern

  PARAM = :second_factor_code
  # The names of the secrets that page asked for again, so a blank one is refused, not taken as "keep the saved one".
  RETYPED = :second_factor_retyped

  Asked = Data.define(:words, :button, :back, :carried, :secrets)

  included do
    helper_method :second_factor_result, :second_factor_asked, :second_factor_problem
  end

  class_methods do
    def require_second_factor(purpose, words:, button:, back:, carry: [], secrets: [], **options)
      raise ArgumentError, "unknown second factor purpose #{purpose.inspect}" unless SecondFactors::PURPOSES.key?(purpose.to_s)

      before_action(**options) { require_second_factor!(purpose:, words:, button:, back:, carry:, secrets:) }
    end
  end

  private

  attr_reader :second_factor_result, :second_factor_asked

  def require_second_factor!(purpose:, **asked)
    asks_second_factor(**asked)
    return second_factor_refused if second_factor_unretyped.any?

    @second_factor_result = SecondFactors.step_up(operator_session: Current.operator_session, code: params[PARAM], purpose:)
    return second_factor_refused unless @second_factor_result.passed?

    flash[:recovery] = "Recovery code used. You have #{@second_factor_result.codes_left} left." if @second_factor_result.recovery
  end

  # What a refusal says and carries: each may be a value, or a lambda run in the controller.
  def asks_second_factor(words:, button:, back:, carry: [], secrets: [])
    value = ->(given) { given.is_a?(Proc) ? instance_exec(&given) : given }
    typed = value.(secrets).map { |field| field.merge(typed: second_factor_retyped.include?(field[:name]) || posted(field[:name]).present?) }
    @second_factor_asked = Asked.new(words: value.(words), button: value.(button), back: value.(back), carried: params.permit(*value.(carry)).to_h, secrets: typed.select { _1[:typed] })
  end

  def second_factor_refused
    result = second_factor_result
    response.headers["Cache-Control"] = "no-store"
    status = result&.status == :locked ? :too_many_requests : :forbidden
    return render("second_factors/refused", status:) unless script_asking?

    render json: { status: result&.status, words: second_factor_asked.words, problem: second_factor_problem }, status:
  end

  # What was wrong with the code, in words, or nil when none was given.
  def second_factor_problem
    case second_factor_result&.status
    when :wrong then "That code didn't match. #{helpers.pluralize(second_factor_result.attempts_left, 'try', plural: 'tries')} left."
    when :reused then "That code was already used. Wait for the next one."
    when :locked then "Too many wrong codes. Try again at #{helpers.local_time_words(second_factor_result.locked_until)}."
    end
  end

  def second_factor_retyped = Array(params[RETYPED]).grep(String)

  # The secrets the page without a script asked for again that came back blank.
  def second_factor_unretyped = second_factor_retyped.any? ? second_factor_asked.secrets.select { posted(_1[:name]).blank? } : []

  # The value posted for a field's name, such as "integration[secret][key]", or nil.
  def posted(name)
    name.scan(/[^\[\]]+/).reduce(params) { |found, key| found.is_a?(ActionController::Parameters) ? found[key] : nil }
  end
end
