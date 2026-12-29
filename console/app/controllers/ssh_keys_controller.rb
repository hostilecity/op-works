# Settings → SSH keys (SSH-KEYS, FR-2.2; mockup keys-settings.html): who can sign in to the instances.
class SshKeysController < ApplicationController
  before_action -> { response.headers["Cache-Control"] = "no-store" }

  def index = @page = SshKeysPage.new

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
end
