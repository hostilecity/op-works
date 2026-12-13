# Destructive actions require typing the resource's name (FR-S.3). The form uses shared/confirm_name, whose button
# stays off until the name matches; the server checks it again here, so a request that skips the page is refused too.
#
#   class InstancesController < ApplicationController
#     include ConfirmsName
#     def retire
#       return refuse_unconfirmed_name(@instance.name, action: :retire) unless name_confirmed?(@instance.name)
#       ...
module ConfirmsName
  PARAM = :confirm_name

  private

  # Leading and trailing whitespace of any kind (a pasted no-break space too) is ignored, as the button's script does.
  def name_confirmed?(expected)
    expected.present? && params[PARAM].to_s.gsub(/\A[[:space:]]+|[[:space:]]+\z/, "") == expected.to_s
  end

  # Shows the form again with the reason, as HTML with 422, so Turbo renders it in place (R67-7). Nothing was done.
  # render_options say what to render, as for render (action: :retire).
  def refuse_unconfirmed_name(expected, **render_options)
    @confirm_name_error = "Nothing was done: type #{expected} exactly to confirm."
    @confirm_name_action = action_name # the form that refused, where a page has more than one
    render(**render_options, status: :unprocessable_content)
  end
end
