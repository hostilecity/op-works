# Why one of the Settings tab's actions can't be done now (SETTINGS-TAB; Resize, Rebuild, Move and Retire): message, the
# server's words, which a refused form and any other caller get; short, the few words the card shows in place of its
# button, with what it links to in brackets; target, where that link goes (InstanceSettingsHelper#blocked_path): a
# change, a run, an address, a screen's name, or [:access, tenant key]; lasting, whether it still holds once another
# action under way ends, so the card says it meanwhile too.
Blocked = Data.define(:message, :short, :target, :lasting) do
  def initialize(message:, short:, target: nil, lasting: false) = super
end
