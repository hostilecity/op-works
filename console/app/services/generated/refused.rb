module Generated
  # Refused to write or delete: reason is :outside (a path the console may never write), :conflict (the name is already
  # declared by another file of the root), :not_generated (a file without the header, such as the six VMs'
  # hand-written files), :edited (the checksum no longer matches), :no_zone (an instance file from a change recorded
  # before VM-DNS-ZONE, which names no DNS zone), or :no_disk_label (one recorded before VM-ONE-SHAPE). diff is a
  # unified diff from what the console would write to what is there, or nil.
  class Refused < StandardError
    attr_reader :reason, :path, :diff

    def initialize(reason, path, message, diff: nil)
      @reason = reason
      @path = path
      @diff = diff
      super(message)
    end
  end
end
