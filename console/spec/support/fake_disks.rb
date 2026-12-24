# The host's VMs as VsphereDisks sees them, for a volume's Detach: what each has now, a take-off that really takes the disk
# off, and errors: an exception raised on every call of a method, or a list of them (nil for none) taken one per call. What
# may be taken off is VsphereDisks' own to say.
class FakeDisks
  # vms: { name => VsphereDisks::Machine }. unread: VMs the host doesn't describe. gone: the file isn't on the datastore.
  attr_accessor :vms, :unread, :errors, :gone, :on_take_off
  attr_reader :calls

  def initialize
    @vms = {}
    @unread = []
    @errors = {}
    @calls = []
  end

  def self.disk(unit, *chain) = VsphereDisks::Disk.new(key: (2000 + unit).to_s, controller: "1000", unit:, kb: 10_485_760, mode: "persistent", chain:)

  def vm!(name, *disks, id: "vm-1", power: "poweredOn", snapshots: false, snapshot_files: [])
    @vms[name] = VsphereDisks::Machine.new(reference: name, name:, id:, version: "1", power:, snapshots:, disks:, snapshot_files:)
  end

  def machine(name) = call(:machine) { @vms[name] }

  def having(path)
    call(:having) { VsphereDisks::Having.new(names: @vms.values.select { _1.has?(VsphereDisks.file(path)) }.map(&:name), unread: @unread) }
  end

  def file?(_path) = call(:file?) { !@gone }

  def removable!(...) = VsphereDisks.allocate.removable!(...)

  # An error given as [:after, error] is raised once the disk is off, as when the answer is lost.
  def take_off(name, path, id:, unit:, off: false)
    late = @errors[:take_off].is_a?(Array) && @errors[:take_off].first == :after ? @errors.delete(:take_off).last : nil
    call(:take_off) do
      raise VsphereDisks::NotTaken, "#{name} was off and isn't any more" if off && @vms.fetch(name).power != "poweredOff"
      disk = removable!(@vms.fetch(name), VsphereDisks.file(path), id:, unit:)
      @vms[name] = @vms[name].with(disks: @vms[name].disks - [ disk ])
      @on_take_off&.call
      raise late if late

      @vms[name]
    end
  end

  def called = calls.uniq

  private

  def call(name)
    @calls << name
    error = @errors[name].is_a?(Array) ? @errors[name].shift : @errors[name]
    raise error if error

    yield
  end
end

# The instance's guest as Runs::VolumeAnsible sees it: whether the volume is mounted, and what its script says in the run's
# log, as Ansible prints it. holding: what still uses the volume; reach: false when nobody gets in.
class FakeVolumeGuest
  attr_accessor :mounted, :says, :reach, :mounts, :before_unmount
  attr_reader :calls

  def initialize
    @mounted = true
    @reach = true
    @mounts = true
    @calls = []
  end

  FINISHED = Runs::AnsibleWork::Recap.new(ok: 3, changed: 1, unreachable: 0, failed: 0)
  FAILED = Runs::AnsibleWork::Recap.new(ok: 1, changed: 0, unreachable: 0, failed: 1, status: 2)

  def unmount(log, _workspace, _tenant, _instance, _name, options: [])
    @calls << [ :unmount, *options ]
    @before_unmount&.call
    return FAILED unless @reach

    log.out("TASK [volumes : Unmount the volume and drop its fstab line] ****")
    if (said = @says.is_a?(Array) ? @says.shift : @says)
      log.out(%(fatal: [db-1.example.net]: FAILED! => {"changed": true, "rc": 1, "stderr": "opw-volume-unmount: #{said}", "stderr_lines": ["opw-volume-unmount: #{said}"]}))
      return FAILED
    end
    @mounted = false
    FINISHED
  end

  def mount(_log, _workspace, _tenant, _instance, volume)
    @calls << [ :mount, volume ]
    return FAILED unless @reach && @mounts

    @mounted = true
    FINISHED
  end

  def problem(instance) = ("Can't reach #{instance}: check that it's on and that its address is right." unless @reach)
end
