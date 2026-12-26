# A console that has had an instance, as every spec's is unless it is tagged :new_console (FIRST-RUN): whether setup is over
# is all that differs, so a spec needs no instance of its own to see the pages of one in use.
RSpec.configure do |config|
  config.before { |example| allow(FirstRun).to receive(:over?).and_return(true) unless example.metadata[:new_console] }
end
