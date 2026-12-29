# Settings → SSH keys (SSH-KEYS, FR-2.2; mockup keys-settings.html): who can sign in to the instances.
class SshKeysController < ApplicationController
  before_action -> { response.headers["Cache-Control"] = "no-store" }

  before_action :load_key, only: %i[keep try_again remove rotate]
  require_second_factor "add_ssh_key", only: :keep, words: -> { "keep the SSH key #{@key.name}" }, button: "Keep it", back: -> { ssh_keys_path }
  require_second_factor "remove_ssh_key", only: :remove, words: -> { "remove the SSH key #{@key.name}" }, button: "Remove", back: -> { ssh_keys_path }, carry: %i[seen]

  require_second_factor "remove_ssh_key", only: :finish_console, words: -> { "finish rotating the console's SSH key" }, button: "Finish", back: -> { ssh_keys_path }, carry: %i[seen]
  require_second_factor "remove_ssh_key", only: :stop_console, words: -> { "stop rotating the console's SSH key" }, button: "Stop", back: -> { ssh_keys_path }
  require_second_factor "remove_ssh_key", only: :remove_console_again, words: -> { "take the console's SSH key off main" }, button: "Try again", back: -> { ssh_keys_path }

  # ?dialog=add or without: the page with that dialog. ?remove=<id>: with the one that asks before a key is removed.
  # ?rotate=<id>: with the one that takes its new public key.
  def index
    @page = SshKeysPage.new
    @removing = SshKey.staying.find_by(id: params[:remove].to_s)&.then { _1 if _1.removable? } if params[:remove]
    @rotating = SshKey.staying.find_by(id: params[:rotate].to_s)&.then { _1 if _1.rotatable? } if params[:rotate]
  end

  # A key for every instance (mockup keys-refused's field): a change to approve. What was typed is never drawn again.
  def create
    return redirect_to(ssh_keys_path, alert: "No key can be added yet.") unless SshKey.addable?

    change = SshKey.add!(name: params[:name].to_s, public_key: params[:public_key], actor: Current.operator)
    redirect_to change_request_path(change), notice: "Adding #{params[:name].to_s.strip}. It needs your approval once it is ready."
  rescue SshKey::Refused => e
    @page, @refused, @typed_name = SshKeysPage.new, e.message, params[:name].to_s.first(63)
    render :index, status: :unprocessable_content
  end

  # Another in its place, swapped on each instance at once: a change to approve. What was typed is never drawn again.
  def rotate
    change = SshKey.add!(rotates: @key, public_key: params[:public_key], actor: Current.operator)
    redirect_to change_request_path(change), notice: "Rotating #{@key.name}. It needs your approval once it is ready."
  rescue SshKey::Refused => e
    @page, @rotating, @rotate_refused = SshKeysPage.new, @key, e.message
    return redirect_to(ssh_keys_path, alert: e.message) if @page.changing # its dialog isn't drawn then

    render :index, status: :unprocessable_content
  end

  # A key that main lists and nobody added here is the owner's: with a code. So is one that goes back on the instances it is missing on, as
  # after a removal that didn't go through.
  def keep
    return redirect_to(ssh_keys_path) if (!@key.stranger && @key.everywhere_at) || @key.removing || @key.earlier_console? # a page from before

    @key.known!(actor: Current.operator)
    @key.put!
    redirect_to ssh_keys_path
  end

  # Once more on the instances that it was approved for and that haven't got it.
  def try_again
    @key.put!
    SshKey.take_off!
    redirect_to ssh_keys_path
  end

  # Off every instance and off main, with a new code, which approves the change (SshKey.removal_allows).
  def remove
    @key.remove!(actor: Current.operator, seen: params[:seen].to_s)
    redirect_to ssh_keys_path
  rescue SshKey::Refused => e
    redirect_to ssh_keys_path, alert: e.message
  end

  # The console's own key (ConsoleKeyRotation): the worker makes another, and a change waits for an approval.
  def rotate_console
    redirect_to change_request_path(ConsoleKeyRotation.start!(actor: Current.operator)), notice: "Rotating the console's key. It needs your approval once it is ready."
  rescue SshKey::Refused => e
    redirect_to ssh_keys_path, alert: e.message
  end

  # Without the instances that are left, with a new code, which also approves taking the old key off main.
  def finish_console
    ConsoleKeyRotation.current&.finish_without!(actor: Current.operator, seen: params[:seen].to_s)
    redirect_to ssh_keys_path
  rescue SshKey::Refused => e
    redirect_to ssh_keys_path, alert: e.message
  end

  # Until the new key is the console's, with a new code, which also approves taking the new one off main.
  def stop_console
    ConsoleKeyRotation.current&.stop!(actor: Current.operator)
    redirect_to ssh_keys_path
  rescue SshKey::Refused => e
    redirect_to ssh_keys_path, alert: e.message
  end

  # One of the rotation's keys off main once more, after that was rejected or failed: with a new code, which approves it.
  def remove_console_again
    ConsoleKeyRotation.current&.remove_again!(actor: Current.operator)
    redirect_to ssh_keys_path
  end

  # What didn't work, now rather than later.
  def try_console_again
    ConsoleKeyRotation.current&.try_again!
    redirect_to ssh_keys_path
  end

  # Once more those that were taken off, from the instances that still have one.
  def take_off_again
    SshKey.take_off!
    redirect_to ssh_keys_path
  end

  # Reads which keys are on each instance, now rather than at the daily read. It changes nothing.
  def read
    return redirect_to(ssh_keys_path, alert: "Set up Instance access in Settings, Integrations first.") unless Integration.for("vm_access").set_up?

    SshKeysPage.new.instances.map(&:tenant).uniq.each { Runs.read_ssh_keys!(tenant: _1, actor: Current.operator) }
    redirect_to ssh_keys_path
  end

  private

  def load_key
    @key = SshKey.personal.find_by(id: params[:id]) or raise ActionController::RoutingError, "no such key"
  end
end
