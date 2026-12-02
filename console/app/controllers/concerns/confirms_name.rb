# Destructive actions require typing the resource's name (FR-S.3). The form uses shared/confirm_name, whose button
# stays off until the name matches; the server checks it again here, so a request that skips the page is refused too.
#
#   class InstancesController < ApplicationController
#     include ConfirmsName
#     def retire
#       return refuse_unconfirmed_name(@instance.name) unless name_confirmed?(@instance.name)
#       ...
module ConfirmsName
  PARAM = :confirm_name

  private

  def name_confirmed?(expected) = expected.present? && params[PARAM].to_s.strip == expected.to_s

  def refuse_unconfirmed_name(expected)
    render plain: "Nothing was done: type #{expected} exactly to confirm.", status: :unprocessable_content
  end
end
