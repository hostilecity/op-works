# A tenant's deploy key (SSH-KEYS; mockups keys-review*.html, keys-tenant.html), on Request instance's Review and on the tenant's
# Settings. The browser makes the pair and sends the public half (JSON), or it is pasted (a form, for a browser that can't).
# The private half is never here. No code is asked for: the approval of the first instance it goes on shows it, and asks.
#
# Putting it on the instances that are there: put, with a code, for a key main has; propose, a change to approve, for one it
# hasn't. try_again tries once more what was approved. take_off: from instances of other tenants, which kept it when they moved. remove: from everywhere, for good.
class DeployKeysController < ApplicationController
  before_action -> { response.headers["Cache-Control"] = "no-store" }
  before_action :load_tenant
  before_action :load_key, only: %i[put propose try_again take_off take_off_again remove remove_again keep]
  require_second_factor "add_ssh_key", only: :put, words: -> { "add #{@tenant.name}'s deploy key to #{[ *@key.missing.map(&:name), *@key.moving_in ].to_sentence}" }, button: "Add", back: -> { back }, carry: %i[seen]
  require_second_factor "remove_ssh_key", only: :take_off, words: -> { "remove #{@tenant.name}'s deploy key from #{@key.elsewhere.map(&:name).to_sentence}" }, button: "Remove", back: -> { back }, carry: %i[seen]
  require_second_factor "remove_ssh_key", only: %i[remove remove_again], words: -> { "remove #{@tenant.name}'s deploy key" }, button: "Remove", back: -> { back }, carry: %i[seen]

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

  def put
    @key.everywhere!(actor: Current.operator, seen: params[:seen].to_s)
    redirect_to back
  rescue SshKey::Refused => e
    redirect_to back, alert: e.message
  end

  def propose
    change = @key.propose!(actor: Current.operator)
    redirect_to change_request_path(change), notice: "Adding #{@tenant.name}'s deploy key. It needs your approval once it is ready."
  rescue SshKey::Refused => e
    redirect_to back, alert: e.message
  end

  def try_again
    Runs.put_keys!(tenant: @tenant.key, actor: Current.operator, change: @key.put_by) if @key.everywhere_at
    redirect_to back
  end

  def take_off
    SshKeyRemoval.ask!(key: @key, actor: Current.operator, seen: params[:seen].to_s)
    redirect_to back
  rescue SshKey::Refused => e
    redirect_to back, alert: e.message
  end

  def take_off_again
    SshKeyRemoval.pending.where(fingerprint: @key.fingerprint).includes(:instance).map { _1.instance.tenant }.uniq.each { Runs.take_keys_off!(tenant: _1, actor: Current.operator) }
    redirect_to back
  end

  def remove
    @key.remove!(actor: Current.operator, seen: params[:seen].to_s)
    redirect_to back
  rescue SshKey::Refused => e
    redirect_to back, alert: e.message
  end

  # Its change failed: another, with a new code.
  def remove_again
    @key.remove_again!(actor: Current.operator)
    redirect_to back
  rescue SshKey::Refused => e
    redirect_to back, alert: e.message
  end

  # Not removed after all, once its change failed. One that waits is rejected on its page, which comes to the same.
  def keep
    @key.with_lock { @key.keep! if @key.removal_change&.failed? && !@key.removal_change.merged? }
    redirect_to back
  end

  private

  def load_key
    @key = SshKey.deploy_of(@tenant.key) or redirect_to(back, alert: "#{@tenant.name} has no deploy key.")
  end

  def load_tenant
    @tenant = Tenant.current.networked.find_by(key: params[:name]) or raise ActionController::RoutingError, "no new tenant #{params[:name].to_s.first(64)}"
  end

  # The page it was pressed on: the operator's own request, or the tenant's Settings.
  def back
    draft = InstanceDraft.find_by(id: params[:draft].to_s, operator: Current.operator) if params[:draft].present?
    draft ? vm_request_step_path(draft, "review") : tenant_path(@tenant.name, tab: "settings", anchor: "deploy_key")
  end
end
