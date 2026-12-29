# Settings → SSH keys (SSH-KEYS, FR-2.2; mockup keys-settings.html): who can sign in to the instances.
class SshKeysController < ApplicationController
  before_action -> { response.headers["Cache-Control"] = "no-store" }

  before_action :load_key, only: %i[keep try_again]
  require_second_factor "add_ssh_key", only: :keep, words: -> { "keep the SSH key #{@key.name}" }, button: "Keep it", back: -> { ssh_keys_path }

  # ?dialog=add: the page with that dialog.
  def index = @page = SshKeysPage.new

  # A key for every instance (mockup keys-refused's field): a change to approve. What was typed is never drawn again.
  def create
    change = SshKey.add!(name: params[:name].to_s, public_key: params[:public_key], actor: Current.operator)
    redirect_to change_request_path(change), notice: "Adding #{params[:name].to_s.strip}. It needs your approval once it is ready."
  rescue SshKey::Refused => e
    @page, @refused, @typed_name = SshKeysPage.new, e.message, params[:name].to_s.first(63)
    render :index, status: :unprocessable_content
  end

  # A key that main lists and nobody added here is the owner's: with a code.
  def keep
    @key.known!(actor: Current.operator)
    redirect_to ssh_keys_path
  end

  # Once more on the instances that it was approved for and that haven't got it.
  def try_again
    Runs.put_owed_keys!(@key)
    redirect_to ssh_keys_path
  end

  # Reads which keys are on each instance, now rather than at the daily read. It changes nothing.
  def read
    return redirect_to(ssh_keys_path, alert: "Set up Instance access in Settings, Integrations first.") unless Integration.for("vm_access").set_up?

    SshKeysPage.new.instances.map(&:tenant).uniq.each { Runs.read_ssh_keys!(tenant: _1, actor: Current.operator) }
    redirect_to ssh_keys_path
  end

  # Tries once more the removals that were asked for with a code (SshKeyRemoval).
  def take_off_again
    SshKeyRemoval.owed_tenants.each { |tenant| Runs.take_keys_off!(tenant:, actor: Current.operator) }
    redirect_to ssh_keys_path
  end

  private

  def load_key
    @key = SshKey.personal.find_by(id: params[:id]) or raise ActionController::RoutingError, "no such key"
  end
end
