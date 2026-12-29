module Runs
  # Which of a tenant's instances main has on one of its rails (RAILS-ADD-DROP), by the files of the tenant's root as they are: the
  # console may not have read an instance yet, or not know its rail. One whose rail can't be told from its file counts too.
  class RailFiles
    INSTANCE = %r{modules/vm"|resource\s+"vsphere_virtual_machine"}
    NETWORK = /^\s*network_id\s*=\s*(?<value>.+)$/
    RAIL = /\Amodule\.placement\.rail_network_ids(?:\.|\[")(?<posture>public|protected|private)(?:"\])?\s*\z/
    FIRST = /\Amodule\.placement\.tenant_network_id\s*\z/ # the rail with the tenant's name

    LEGACY = /\Amodule\.placement\.network_ids(?:\.|\[")(?:public|protected|private)(?:"\])?\s*\z/ # a legacy /24, so on no rail

    # root: the folder in a checkout.
    def initialize(root) = @root = root

    # The files with an instance on the rail, by name: [those on it, those that don't say].
    def on(rail)
      files = @root.directory? ? @root.children.select { _1.extname == ".tf" }.sort : []
      found = files.to_h { |file| [ file.basename.to_s, rails_in(file, rail) ] }
      [ true, nil ].map { |said| found.filter_map { |name, all| name if all.include?(said) } }
    end

    private

    # For each instance in the file, whether it is on the rail; nil when that isn't clear.
    def rails_in(file, rail)
      return [ nil ] if file.symlink?

      text = file.read.gsub(%r{^\s*/\*.*?\*/}m, "").gsub(%r{^\s*(?:#|//).*$}, "")
      count = text.scan(INSTANCE).size
      return [] if count.zero?

      said = text.scan(NETWORK).flatten.map { |value| on?(value.sub(/\s+(?:#|\/\/).*\z/, "").strip, rail) }
      said.size < count ? said + [ nil ] : said
    end

    def on?(value, rail)
      return !rail.long_key? if value.match?(FIRST)
      return false if value.match?(LEGACY)

      (posture = value[RAIL, :posture]) && rail.long_key? ? posture == rail.posture : (false if posture)
    end
  end
end
