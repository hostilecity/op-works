# vSphere as Runs::VolumeSequence sees one VM, for a Grow's and a rebuild's power sequence: its power state, a shutdown
# that takes polls, the disk sizes read in turn, and errors: an exception raised on every call of a method, or a list of
# them (nil for none) taken one per call.
class FakeEsxi
  attr_accessor :state, :sizes, :boots, :shutdown_polls, :errors
  attr_reader :calls

  def initialize
    @state = "poweredOn"
    @sizes = [ 100, 200 ]
    @boots = true
    @shutdown_polls = 1
    @errors = {}
    @calls = []
  end

  def power_state(vm) = call(:power_state, vm) { settle || @state }
  def shutdown_guest(vm) = call(:shutdown_guest, vm) { @shutting = @shutdown_polls }

  def power_on(vm) = call(:power_on, vm) { @state = "poweredOn" if @state }
  def tools_running?(vm) = call(:tools_running?, vm) { @boots }
  def attached_disk_gb(vm, _path) = call(:attached_disk_gb, vm) { size }
  def file_disk_gb(path) = call(:file_disk_gb, path) { size }

  def called = calls.map(&:first)

  private

  def settle
    return nil unless @shutting && (@shutting -= 1) <= 0

    @shutting = nil
    @state = "poweredOff"
    nil
  end

  def size = @sizes.size > 1 ? @sizes.shift : @sizes.first

  def call(name, *args)
    @calls << [ name, *args ]
    error = @errors[name].is_a?(Array) ? @errors[name].shift : @errors[name]
    raise error if error

    yield
  end
end
