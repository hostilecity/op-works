# The disks of the host's VMs over its vSphere API, and the one request that takes a volume's disk off its VM
# (VOLUME-DELETE-ATTACHED, ADR 0017). Worker only, as VsphereGuestinfo.
#
# A VM "has" a volume's file when it is a disk's own file or any parent in its backing chain, in the VM's disks now or in any
# of its snapshots: after a snapshot the disk's own file is a new one, and the volume's file only its parent. Compared by the
# own file alone, the volume would look taken off while it is attached.
class VsphereDisks < VsphereGuestinfo
  XSI = "http://www.w3.org/2001/XMLSchema-instance".freeze

  # What the host has isn't what may be taken off: nothing was sent.
  class NotTaken < Error; end

  # unit: its SCSI target, as the console numbers a volume's. chain: its own file, then each parent's.
  Disk = Data.define(:key, :controller, :unit, :kb, :mode, :chain) do
    def file = chain.first

    # The system disk (modules/vm).
    def system? = unit == 0
  end

  # id: its UUID, as Terraform's. version: vSphere's mark of its configuration, which any change of it changes.
  # snapshot_files: every file its snapshots' disks have.
  Machine = Data.define(:reference, :name, :id, :version, :power, :snapshots, :disks, :snapshot_files) do
    def has?(file) = disks.any? { _1.chain.include?(file) } || snapshot_files.include?(file)
  end

  # names: the VMs that have the file. unread: those the host didn't describe, which may have it, by name where it said one.
  Having = Data.define(:names, :unread) do
    def none? = names.empty? && unread.empty?
  end

  # The file's name as vSphere gives it, from the path the console keeps (volumes/<instance>/<name>.vmdk).
  def self.file(path) = "[#{DATASTORE}] #{path}"

  # The VM called name as it is now, or nil when there is none.
  def machine(name)
    session(name) { |content, vm| with_system_disk(described(content, vm)) }
  end

  # Every VM on the host is looked at, whatever its name: only when none has the file is the volume off.
  def having(path)
    file = self.class.file(path)
    connected do |content|
      folder = find(text(content, "searchIndex"), "#{DATACENTER}/vm") or raise Error, "the host has no VM folder"
      vms = references(object_properties(content, "Folder", folder, "childEntity"), "childEntity")
      raise Error, "the host listed no VMs, so its answer can't be trusted" if vms.empty?

      names, unread = [], []
      vms.each do |vm|
        machine = described(content, vm)
        names << machine.name if machine.has?(file)
      rescue Error => e
        raise if e.is_a?(Refused)

        unread << name_of(content, vm)
      end
      Having.new(names:, unread:)
    end
  end

  # Takes the disk with exactly this file off the VM called name, keeping the file, and reads the VM again: every other disk
  # must be as it was. id: the VM the owner approved. unit: the volume's. off: it was read as off, so nothing proved its
  # unmount again: refused once it is on. Returns the VM as it is now.
  #
  # NotTaken: what is there isn't that, so nothing was sent. Denied and Fault: the host refused, and nothing was done: its
  # answer to the request itself, or to a read before it, or its task that failed for want of the privilege. Any other
  # Error, or no answer: it may have been done, so the VM is to be read again. So is whatever fails once it was sent.
  def take_off(name, path, id:, unit:, off: false)
    file = self.class.file(path)
    session(name) do |content, vm|
      before = with_system_disk(described(content, vm))
      raise NotTaken, "#{name} was off and isn't any more" if off && before.power != "poweredOff"

      disk = removable!(before, file, id:, unit:)
      after = once_sent(soap(self.class.removal(before, disk))) do |task|
        wait_task(content, task)
        with_system_disk(described(content, vm))
      end
      raise Error, "#{name} still has #{file} after the host took it off" if after.has?(file)
      raise Error, "#{name}'s other disks aren't as they were after #{file} was taken off" unless after.disks == before.disks - [ disk ]

      after
    end || raise(NotTaken, "the host has no VM called #{name}")
  end

  # The request, for one device, with no file operation: the disk's file is kept. It carries the VM's version, so the host
  # refuses it if the VM changed since it was read. The hand test's own (tf-config/test-rename/detach.xml), which a spec
  # holds it to.
  def self.removal(machine, disk)
    x = ->(value) { ERB::Util.html_escape(value.to_s) }
    "<vim25:ReconfigVM_Task><vim25:_this type=\"VirtualMachine\">#{x.(machine.reference)}</vim25:_this><vim25:spec><vim25:changeVersion>#{x.(machine.version)}</vim25:changeVersion><vim25:deviceChange>" \
      "<vim25:operation>remove</vim25:operation><vim25:device xsi:type=\"vim25:VirtualDisk\"><vim25:key>#{x.(disk.key)}</vim25:key><vim25:backing xsi:type=\"vim25:VirtualDiskFlatVer2BackingInfo\">" \
      "<vim25:fileName>#{x.(disk.file)}</vim25:fileName><vim25:diskMode>#{x.(disk.mode)}</vim25:diskMode></vim25:backing><vim25:controllerKey>#{x.(disk.controller)}</vim25:controllerKey>" \
      "<vim25:unitNumber>#{x.(disk.unit)}</vim25:unitNumber><vim25:capacityInKB>#{x.(disk.kb)}</vim25:capacityInKB></vim25:device></vim25:deviceChange></vim25:spec></vim25:ReconfigVM_Task>"
  end

  # The one disk that may be taken off, or NotTaken saying why not. Also for a look before anything is touched.
  def removable!(machine, file, id:, unit:)
    name = machine.name
    raise NotTaken, "the host didn't say which VM #{name} is, or its version" if machine.id.blank? || machine.version.blank?
    raise NotTaken, "#{name} isn't the VM it was: it was made again since" unless machine.id == id
    raise NotTaken, "#{name} has a snapshot: remove it in ESXi first" if machine.snapshots

    found = machine.disks.select { _1.chain.include?(file) }
    raise NotTaken, "#{name} has #{found.size} disks with #{file}, not one" unless found.one?

    disk = found.sole
    raise NotTaken, "#{file} is under another file on #{name}, as after a snapshot: remove it in ESXi first" unless disk.chain == [ file ]
    raise NotTaken, "#{file} is #{name}'s system disk" if disk.system?
    raise NotTaken, "#{file} is at SCSI unit #{disk.unit} on #{name}, not #{unit}" unless disk.unit == unit
    raise NotTaken, "the host didn't say which device #{file} is on #{name}" if disk.key.blank? || disk.controller.blank?

    disk
  end

  private

  # A VM the host doesn't describe whole often has a name all the same.
  def name_of(content, vm)
    properties(content, vm, "name").at_xpath("//vim25:propSet[vim25:name='name']/vim25:val", NS)&.text.presence || "VM #{vm}"
  rescue Error => e
    raise if e.is_a?(Refused)

    "VM #{vm}"
  end

  # What follows the request, given its task: a refusal here (its task gone or not to be read, the session ended) says
  # nothing of the request, so it is a plain Error. Only the task's own failure for want of the privilege stays Denied.
  def once_sent(answer)
    task = answer.at_xpath("//vim25:returnval", NS)&.text.presence or raise Error, "the host named no task for the request"
    yield task
  rescue TaskDenied
    raise
  rescue Error => e
    raise Error, e.message
  end

  # For the VM being changed: an answer without its system disk would read as a volume that is off already. Another VM may
  # have none, or have it at another unit.
  def with_system_disk(machine)
    raise Error, "the host didn't list #{machine.name}'s system disk, so its answer can't be trusted" unless machine.disks.any?(&:system?)

    machine
  end

  def described(content, vm)
    found = properties(content, vm, "name", "config.uuid", "config.changeVersion", "config.hardware.device", "runtime.powerState", "snapshot")
    value = ->(path) { found.at_xpath("//vim25:propSet[vim25:name='#{path}']/vim25:val", NS) }
    raise Error, "the host didn't say everything asked about #{value.('name')&.text || vm}" if found.at_xpath("//vim25:missingSet", NS)

    disks = disks_in(value.("config.hardware.device"))
    snapshots = value.("snapshot")
    files = snapshots ? snapshot_references(snapshots).flat_map { snapshot_files(content, _1) } : []
    Machine.new(reference: vm, name: value.("name")&.text, id: value.("config.uuid")&.text, version: value.("config.changeVersion")&.text, power: value.("runtime.powerState")&.text,
                snapshots: !snapshots.nil?, disks:, snapshot_files: files.uniq)
  end

  def snapshot_references(snapshots)
    found = snapshots.xpath(".//vim25:snapshot[@type='VirtualMachineSnapshot']|.//vim25:currentSnapshot", NS).map(&:text).uniq
    raise Error, "the host didn't say which snapshots a VM has" if found.empty? || found.any?(&:blank?)

    found
  end

  def snapshot_files(content, snapshot)
    disks_in(object_properties(content, "VirtualMachineSnapshot", snapshot, "config.hardware.device")).flat_map(&:chain)
  end

  # Every VM and snapshot has devices, its controllers at least: an answer with none isn't one with no disks. Nor is a disk
  # described without its size, or without the name of its file or of any under it, one that hasn't the file looked for.
  def disks_in(node)
    raise Error, "the host didn't list a VM's devices" unless node&.at_xpath(".//vim25:VirtualDevice", NS)

    node.xpath(".//vim25:VirtualDevice", NS).select { _1.attribute_with_ns("type", XSI)&.value.to_s.split(":").last == "VirtualDisk" }.map do |device|
      at = ->(path) { device.at_xpath(path, NS)&.text }
      files = device.xpath("vim25:backing/descendant-or-self::*[self::vim25:backing or self::vim25:parent]", NS).map { _1.at_xpath("vim25:fileName", NS)&.text }
      raise Error, "the host didn't say everything about a VM's disk" if at.("vim25:capacityInKB").blank? || files.empty? || files.any?(&:blank?)

      Disk.new(key: at.("vim25:key"), controller: at.("vim25:controllerKey"), unit: at.("vim25:unitNumber")&.to_i, kb: at.("vim25:capacityInKB").to_i, mode: at.("vim25:backing/vim25:diskMode"),
               chain: files)
    end
  end

  def references(answer, path)
    answer.xpath("//vim25:propSet[vim25:name='#{path}']/vim25:val/vim25:ManagedObjectReference", NS).select { _1["type"] == "VirtualMachine" }.map(&:text)
  end
end
