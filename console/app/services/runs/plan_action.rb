module Runs
  # One thing a plan would do to one resource, for a change's summary (CHANGE-PAGE): what kind of action, and each setting
  # it changes. Every value is read through before and after, or a Leaf, which give "a hidden value" for one Terraform
  # marks sensitive, so a summary can't hold one by mistake.
  class PlanAction
    HIDDEN = "a hidden value".freeze
    LATER = "known once it's done".freeze

    # One setting that changes. path: its keys from the resource down (["disk", 0, "size"]); key: the same with each
    # list position as [] ("disk[].size"), which rules go by. hidden: marked sensitive, before or after; unknown: only
    # known after the apply.
    Leaf = Data.define(:path, :before, :after, :hidden, :unknown) do
      def key = path.each_with_object(+"") { |part, words| words << (part.is_a?(Integer) ? "[]" : "#{'.' unless words.empty?}#{part}") }

      def name = path.each_with_object(+"") { |part, words| words << (part.is_a?(Integer) ? "[#{part}]" : "#{'.' unless words.empty?}#{part}") }

      def top = path.first.to_s
    end

    attr_reader :root, :address, :type, :actions

    # change: as resource_changes has it; root: the key of the root whose plan it is.
    def initialize(change, root:)
      @change = change
      @root = root
      @address = change["address"].to_s
      @type = change["type"].to_s
      @actions = Array(change.dig("change", "actions")).map(&:to_s)
    end

    def create? = actions == %w[create] && !import?

    def update? = actions == %w[update] && !import?

    def delete? = actions == %w[delete]

    def forget? = actions == %w[forget]

    def replace? = actions.include?("create") && actions.include?("delete")

    def import? = @change.dig("change", "importing").present?

    # Whether something that exists goes away: deleted, alone or to be made again.
    def destroys? = actions.include?("delete")

    # A leftover copy of a resource, not the resource itself: no rule describes one.
    def deposed? = @change["deposed"].present?

    def managed? = @change["mode"] != "data"

    WORDS = { %w[create] => "created", %w[update] => "updated in place", %w[delete] => "deleted", %w[forget] => "no longer managed, and left as it is",
              %w[delete create] => "deleted and created again", %w[create delete] => "created again, then the old one deleted" }.freeze

    # The action in words. One Terraform may add later is given as it is.
    def words
      said = WORDS.fetch(actions) { (actions - [ "no-op" ]).join(" and ") }
      said = [ ("imported" if import?), said.presence ].compact.join(", ")
      deposed? ? "#{said} (a leftover copy)" : said
    end

    # A value before or after the action, by its keys.
    def before(*path) = read("before", path)

    def after(*path) = read("after", path)

    # A list of blocks (disks), as it is before or after; nil when anything in it is marked sensitive.
    def blocks(side, name)
      return nil if hidden?([ name ])

      Array(@change.dig("change", side).to_h[name]).map(&:to_h)
    end

    def unknown_blocks(name) = Array(@change.dig("change", "after_unknown").then { _1.is_a?(Hash) ? _1[name] : nil }).map { _1.is_a?(Hash) ? _1 : {} }

    # Every setting that differs, or is only known after the apply.
    def changed
      @changed ||= begin
        old, new = leaves(@change.dig("change", "before")), leaves(@change.dig("change", "after"))
        later = marked(@change.dig("change", "after_unknown"))
        paths = old.keys | new.keys | later
        # An empty list before and its items after are one setting's change, the items'.
        paths.reject { |path| old[path].blank? && new[path].blank? && !later.include?(path) && paths.any? { _1.size > path.size && _1.first(path.size) == path } }
             .select { |path| old[path] != new[path] || later.include?(path) }
             .map { |path| Leaf.new(path:, before: old[path], after: new[path], hidden: hidden?(path), unknown: later.include?(path)) }
      end
    end

    private

    def read(side, path)
      return HIDDEN if hidden?(path)
      return LATER if side == "after" && under?(@change.dig("change", "after_unknown"), path)

      path.reduce(@change.dig("change", side)) { |value, key| (value.is_a?(Hash) || (value.is_a?(Array) && key.is_a?(Integer))) ? value[key] : nil }
    end

    # Whether Terraform marks the setting, anything it is in or anything in it as sensitive, before or after.
    def hidden?(path)
      %w[before_sensitive after_sensitive].any? do |side|
        mask = @change.dig("change", side)
        under?(mask, path) || marked(mask).any? { _1.first(path.size) == path }
      end
    end

    # Whether the mark is on the setting or anything it is in.
    def under?(mask, path) = marked(mask).any? { path.first(_1.size) == _1 }

    # Where a mask (after_unknown, after_sensitive) says true, as paths. A list of plain values is one setting.
    def marked(mask, path = [])
      case mask
      when true then [ path.last.is_a?(Integer) ? path[..-2] : path ]
      when Hash then mask.flat_map { |key, value| marked(value, path + [ key ]) }
      when Array then mask.each_with_index.flat_map { |value, i| marked(value, path + [ i ]) }.uniq
      else []
      end
    end

    def leaves(value, path = [])
      if value.is_a?(Hash) && value.any? then value.reduce({}) { |found, (key, inner)| found.merge(leaves(inner, path + [ key ])) }
      elsif value.is_a?(Array) && value.any? { _1.is_a?(Hash) || _1.is_a?(Array) }
        value.each_with_index.reduce({}) { |found, (inner, i)| found.merge(leaves(inner, path + [ i ])) }
      elsif path.empty? then {}
      else { path => value }
      end
    end
  end
end
