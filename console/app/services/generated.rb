# Files the console generates (P2-GENERATED, FR-2.4, ADR 0004): one per instance, instance_<name>.tf in its project's
# Terraform root. Each carries a header saying so and a checksum of its body. The console overwrites or deletes only a
# file whose checksum still matches, never one edited by hand or one it didn't generate, and shows the difference.
module Generated
  # Refused to write or delete: reason is :outside (a path the console may never write), :not_generated (a file without
  # the header, such as the six VMs' hand-written files) or :edited (the checksum no longer matches). diff is a unified
  # diff from what the console would write to what is there, or nil.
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
