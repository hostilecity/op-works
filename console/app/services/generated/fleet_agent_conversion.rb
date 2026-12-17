module Generated
  # The one-off rewrite of FLEET-AGENT-VAR-CLEANUP, run by bin/rails vms:drop_fleet_agent on a checkout:
  #
  # - every current instance file in a VM root that still sets fleet_agent (written before FLEET-AGENT-SERVICE) rendered
  #   again with the console's generator from its last values, without that line, so its checksum stays the console's.
  #   modules/vm has ignored the variable since FLEET-AGENT-SERVICE, so each plan shows no change;
  # - every change recorded with an instance file's values and every instance's recorded file values lose fleet_agent,
  #   so old changes, resizes and moves render the file without it too.
  #
  # A file is rewritten only when it is exactly what the console would have written from its last values and its own
  # fleet_agent line (so nothing but that line and the checksum changes), and in the current form (its zone by name, its
  # disk label). Nothing is written unless every file can be, and nothing at all while a change of an instance file is
  # open, since its pull request has the line. Idempotent: run it again after the merge to clean what was recorded since.
  class FleetAgentConversion
    class Refused < StandardError; end

    Result = Data.define(:written, :changes, :instances)

    LINE = /^  fleet_agent\s+= (true|false)$/

    def initialize(root:)
      @root = Pathname(root)
    end

    # Raises Refused, writing nothing, when any file can't be rewritten.
    def call
      raise Refused, "#{@root} has no tf-config/: pass ROOT=<a checkout of op-works> (the console's image holds none)" unless @root.join("tf-config").directory?

      open = ChangeRequest.pending.where(kind: OneShapeConversion::INSTANCE_KINDS).order(:id).first
      raise Refused, "Change ##{open.id} (#{open.title}) is open, and its pull request sets fleet_agent: finish or close it first" if open

      planned = files.filter_map { |path| [ path, rendered(path) ] if LINE.match?(path.read) }
      planned.each { |path, file| path.write(file.content) }
      changes, instances = backfill
      Result.new(written: planned.map { |path, _| relative(path) }, changes:, instances:)
    end

    private

    def files
      Tenants::Roots.vm.flat_map { |key| @root.join(Tenants::Roots.path(key)).glob("instance_*.tf").sort }.each do |path|
        raise Refused, "#{relative(path)} is a symlink: not writing through it" if path.symlink?
      end
    end

    # The file rendered without the line, checked against the file on disk: the console's file from its last values and
    # the fleet_agent the file itself sets (recorded values may have lost it already, on a second run before the merge).
    def rendered(path)
      tenant = Tenants::Roots.key_at(relative(path.dirname))
      name = path.basename(".tf").to_s.delete_prefix("instance_")
      instance = Instance.current.find_by(tenant:, name:)
      values = instance && ChangeRequest.last_generated_values(instance)
      raise Refused, "#{relative(path)} has no values the console generated it from: plan #{Tenants::Roots.label(tenant)} first" unless values

      existing = path.read
      values = values.symbolize_keys.except(:fleet_agent).merge(tenant:)
      unless Header.wraps?(existing, InstanceFile.new(**values, fleet_agent: existing[LINE, 1] == "true").body)
        raise Refused, "#{relative(path)} isn't the file the console generated from its last values: not rewriting it"
      end

      file = InstanceFile.new(**values)
      raise Refused, "#{relative(path)} is in a form from before VM-DNS-ZONE or VM-ONE-SHAPE: convert it first" unless file.writable?

      file
    end

    # fleet_agent out of every recorded value set. Returns how many changes and instances lost it.
    def backfill
      ChangeRequest.transaction do
        changes = ChangeRequest.find_each.count do |change|
          next false unless change.files.any? { _1["write"].is_a?(Hash) && _1["write"].key?("fleet_agent") }

          change.update_columns(files: change.files.map { _1["write"].is_a?(Hash) ? _1.merge("write" => _1["write"].except("fleet_agent")) : _1 })
        end
        instances = Instance.where.not(file_values: nil).find_each.count do |instance|
          instance.file_values.key?("fleet_agent") && instance.update_columns(file_values: instance.file_values.except("fleet_agent"))
        end
        [ changes, instances ]
      end
    end

    def relative(path) = path.relative_path_from(@root).to_s
  end
end
