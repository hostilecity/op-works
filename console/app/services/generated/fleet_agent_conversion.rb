module Generated
  # The one-off rewrite of FLEET-AGENT-VAR-CLEANUP, run by bin/rails vms:drop_fleet_agent on a checkout, in two runs:
  #
  # - rewrite (before the merge): every current instance file in a VM root that still sets fleet_agent (written before
  #   FLEET-AGENT-SERVICE) rendered again with the console's generator from its last values, without that line, so its
  #   checksum stays the console's, and written through Writer. modules/vm has ignored the variable since
  #   FLEET-AGENT-SERVICE, so each plan shows no change. It writes files only: the database is left alone, so a pull
  #   request that never merges leaves nothing behind;
  # - clean (CLEAN_VALUES=1, after the merge, on a checkout of the new main): fleet_agent out of each such instance's
  #   recorded file values and out of its last merged change (what ChangeRequest.last_generated_values reads), so a
  #   later resize or move doesn't write the line back. Only once the instance's file in the checkout no longer sets it
  #   and is the console's from those values without it. Every other change record keeps its history.
  #
  # A file is rewritten only when it is exactly what the console would have written from its last values and its own
  # fleet_agent line (so nothing but that line, the alignment and the header changes), and in the current form (its zone
  # by name, its disk label). Nothing at all while a change of an instance file is open, since its pull request has the
  # line. Every check runs before anything is written. Idempotent.
  class FleetAgentConversion
    class Refused < StandardError; end

    Result = Data.define(:written, :changes, :instances)

    LINE = /^  fleet_agent\s+= (true|false)$/

    def initialize(root:, clean: false)
      @root = Pathname(root)
      @clean = clean
    end

    # Raises Refused, writing nothing, when any file can't be rewritten or any value cleaned.
    def call
      raise Refused, "#{@root} has no tf-config/: pass ROOT=<a checkout of op-works> (the console's image holds none)" unless @root.join("tf-config").directory?
      raise Refused, "#{@root} is a symlink: pass the checkout's own path" if @root.symlink?

      open = ChangeRequest.pending.where(kind: OneShapeConversion::INSTANCE_KINDS).order(:id).first
      raise Refused, "Change ##{open.id} (#{open.title}) is open, and its pull request sets fleet_agent: finish or close it first" if open

      @real_root = @root.realpath
      @clean ? clean : rewrite
    end

    private

    def rewrite
      planned = files.filter_map { |path| rendered(path) if LINE.match?(path.read) }
      writer = Writer.new(@root)
      planned.each { writer.write(_1) }
      Result.new(written: planned.map(&:path), changes: 0, instances: 0)
    rescue Generated::Refused => e
      raise Refused, "#{e.message} Files before it may be written: start again from a fresh checkout."
    end

    def files = Tenants::Roots.vm.flat_map { |key| @root.join(Tenants::Roots.path(key)).glob("instance_*.tf").sort }.each { inside!(_1) }

    # The file itself no symlink, and its real path under ROOT's (a folder linked out of the checkout is refused too).
    def inside!(path)
      raise Refused, "#{relative(path)} is a symlink: not writing through it" if path.symlink?
      raise Refused, "#{relative(path)} is outside #{@root}: not writing through it" unless path.realpath.to_s.start_with?("#{@real_root}/")
    end

    # The file rendered without the line, checked against the file on disk: the console's file from its last values and
    # the fleet_agent the file itself sets (recorded values lose it only in the clean run, after the merge).
    def rendered(path)
      _, values = recorded(path)
      existing = path.read
      unless Header.wraps?(existing, InstanceFile.new(**values, fleet_agent: existing[LINE, 1] == "true").body)
        raise Refused, "#{relative(path)} isn't the file the console generated from its last values: not rewriting it"
      end

      file = InstanceFile.new(**values)
      raise Refused, "#{relative(path)} is in a form from before VM-DNS-ZONE or VM-ONE-SHAPE: convert it first" unless file.writable?

      file
    end

    # The instance a file is for and its last values, without fleet_agent, as InstanceFile takes them.
    def recorded(path)
      tenant = Tenants::Roots.key_at(relative(path.dirname))
      name = path.basename(".tf").to_s.delete_prefix("instance_")
      instance = Instance.current.find_by(tenant:, name:)
      values = instance && ChangeRequest.last_generated_values(instance)
      raise Refused, "#{relative(path)} has no values the console generated it from: plan #{Tenants::Roots.label(tenant)} first" unless values

      [ instance, values.symbolize_keys.except(:fleet_agent).merge(tenant:) ]
    end

    # fleet_agent out of the recorded values that feed a later render, for each instance whose file in the checkout is
    # already rewritten. Refused while any file still sets it: merge the rewrite first.
    def clean
      paths = files
      if (left = paths.find { LINE.match?(_1.read) })
        raise Refused, "#{relative(left)} still sets fleet_agent: merge the rewrite, then run this on a checkout of the new main"
      end

      cleaned = paths.filter_map { |path| cleanable(path) }
      instances = cleaned.count { carries?(_1.first.file_values) }
      ChangeRequest.transaction do
        cleaned.each do |instance, change|
          instance.update_columns(file_values: instance.file_values.except("fleet_agent")) if carries?(instance.file_values)
          change&.update_columns(files: change.files.map { _1["write"].is_a?(Hash) ? _1.merge("write" => _1["write"].except("fleet_agent")) : _1 })
        end
      end
      Result.new(written: [], changes: cleaned.count { _2 }, instances:)
    end

    # [instance, its last merged change when that carries fleet_agent] when either carries it and the file is the console's
    # from its values without it; nil when neither carries it.
    def cleanable(path)
      instance, values = recorded(path)
      change = ChangeRequest.last_merged(instance)
      change = nil unless change&.files&.any? { carries?(_1["write"]) }
      return nil unless carries?(instance.file_values) || change

      unless Header.wraps?(path.read, InstanceFile.new(**values).body)
        raise Refused, "#{relative(path)} isn't the file the console generates from its last values without fleet_agent: plan #{instance.tenant_label}, then run this again"
      end

      [ instance, change ]
    end

    def carries?(values) = values.is_a?(Hash) && values.key?("fleet_agent")

    def relative(path) = path.relative_path_from(@root).to_s
  end
end
