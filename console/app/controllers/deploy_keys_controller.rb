# An instance's own deploy key (DEPLOY-KEY-INSTANCE; mockups deploy-key-*.html): on Request instance's Review, where it goes with the request, and
# in the Settings of an instance that is there, where it is a change to approve. The browser makes the pair and sends the public half
# (JSON), or it is pasted (a form, for a browser that can't too). The private half is never here. Neither asks for a code: the approval
# shows the key, and asks.
class DeployKeysController < ApplicationController
  before_action -> { response.headers["Cache-Control"] = "no-store" }
  before_action :load_draft, only: %i[request_key not_needed]
  before_action :load_instance, only: %i[create keep try_again remove]
  require_second_factor "add_ssh_key", only: :keep, words: -> { "keep #{@instance.name}'s deploy key" }, button: "Keep it", back: -> { back }
  require_second_factor "remove_ssh_key", only: :remove, words: -> { "remove #{@instance.name}'s deploy key" }, button: "Remove", back: -> { back }, carry: %i[seen]

  def request_key
    key = made
    @draft.give_key!(key, replaces: params[:replaces].presence&.to_s)
    answer(key, "Saved the deploy key.")
  rescue SshKey::Refused => e
    refuse(e)
  end

  # Nothing is deployed to it. One can still be made.
  def not_needed
    @draft.give_key!("none", replaces: params[:replaces].presence&.to_s)
    redirect_to back
  rescue SshKey::Refused => e
    redirect_to back, alert: e.message
  end

  def create
    key = made
    change = InstanceKey.propose!(instance: @instance, key:, actor: Current.operator, replaces: params[:replaces].presence&.to_s)
    answer(key, "#{params[:replaces].present? ? 'Replacing' : 'Adding'} #{@instance.name}'s deploy key. It needs your approval once it is ready.", change:)
  rescue SshKey::Refused => e
    refuse(e)
  end

  # One that main has and nobody made here is the owner's: with a code.
  def keep
    InstanceKey.keep!(@instance, actor: Current.operator)
    redirect_to back
  end

  # Off main and off the instance, with a new code, which approves the change (InstanceKey.removal_allows).
  def remove
    InstanceKey.remove!(instance: @instance, actor: Current.operator, seen: params[:seen].to_s)
    redirect_to back
  rescue SshKey::Refused => e
    redirect_to back, alert: e.message
  end

  # Once more what was approved.
  def try_again
    Runs.put_owed_keys!(@instance.tenant, actor: Current.operator)
    redirect_to back
  end

  private

  def made = InstanceKey.made(params[:public_key], actor: Current.operator, fingerprint: params[:fingerprint].presence&.to_s)

  def answer(key, notice, change: nil)
    respond_to do |format|
      format.json { render json: { fingerprint: Integrations::InstanceAccess.fingerprint(key["public_key"]), change: (change_request_path(change) if change) }.compact, status: :created }
      format.html { redirect_to change ? change_request_path(change) : back, notice: }
    end
  end

  def refuse(error)
    respond_to do |format|
      format.json { render json: { error: error.message }, status: :unprocessable_content }
      format.html { redirect_to back, alert: error.message }
    end
  end

  def load_draft
    @draft = InstanceDraft.find_by(id: params[:id].to_s, operator: Current.operator) or raise ActionController::RoutingError, "no such request"
  end

  def load_instance = @instance = Instance.current.find(params[:id])

  def back = @draft ? vm_request_step_path(@draft, "review") : helpers.setting_card_path(@instance, :deploy_key)
end
