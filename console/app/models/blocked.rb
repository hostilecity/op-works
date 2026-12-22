# Why one of the Settings tab's actions can't be done now (SETTINGS-TAB; Resize, Rebuild, Move and Retire): message, the
# server's words, which a refused form and any other caller get; short, the few words the card shows in place of its
# button, with what it links to in brackets; target, where that link goes (InstanceSettingsHelper#blocked_path): a
# change, a run, an address, a screen's name, or [:access, tenant key].
Blocked = Data.define(:message, :short, :target) do
  def initialize(message:, short:, target: nil) = super

  # Whether another action's end leaves it as it is: it isn't waiting for anything the console links to.
  def lasting? = target.nil? || target.is_a?(String)
end
