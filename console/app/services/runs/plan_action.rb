module Runs
  # One thing a plan would do to one resource, for a change's summary (CHANGE-PAGE): what kind of action, and each setting
  # it changes. Every value is read through before and after, or a Leaf, which give "a hidden value" for one Terraform
  # marks sensitive, so a summary can't hold one by mistake.
  class PlanAction
    HIDDEN = "a hidden value".freeze
    LATER = "known once it's done".freeze

    # One setting that changes. path: its keys from the resource down (["disk", 0, "size"]); key: the same with each
    # list position as [] ("disk[].size"), which rules go by. hidden: marked sensitive, before or after; unknown: only
    # known after the apply. A disk's second key is its volume's file or its label; added, dropped: that disk is only there
    # after, or only before.
    Leaf = Data.define(:path, :before, :after, :hidden, :unknown, :added, :dropped) do
      def key = path.each_with_index.with_object(+"") { |(part, i), words| words << (part.is_a?(Integer) || (i == 1 && path.first == "disk") ? "[]" : "#{'.' unless words.empty?}#{part}") }

      def name = path.each_with_object(+"") { |part, words| words << (part.is_a?(Integer) || (!words.empty? && words == "disk") ? "[#{part}]" : "#{'.' unless words.empty?}#{part}") }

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

    # As the plan has it.
    def planned = @change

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

    # A value before or after the action, by its keys. A disk is known by its volume's file or its label, not its place in
    # the list: before("disk", "disk0", "size").
    def before(*path) = read("before", path)

    def after(*path) = read("after", path)

    # The disks before or after, by what each is known by; nil when a sensitive mark covers one, or two can't be told
    # apart.
    def disks(side)
      return nil if hidden?([ "disk" ])

      held = sides[side].to_h["disk"]
      held.is_a?(Hash) ? held : ({} if held.blank?)
    end

    # Whether a list holds one thing, which only the apply will know (a new thing's ID), and nothing beside it.
    def one_to_come?(name)
      later = @change.dig("change", "after_unknown")
      raw = Array(@change.dig("change", "after").to_h[name])
      later.is_a?(Hash) && later[name] == [ true ] && raw.size <= 1 && raw.compact.empty?
    end

    # Every setting that differs, or is only known after the apply.
    def changed
      @changed ||= begin
        old, new = leaves(sides["before"]), leaves(sides["after"])
        later = marked(sides["after_unknown"])
        paths = old.keys | new.keys | later
        # An empty list before and its items after are one setting's change, the items'.
        paths.reject { |path| old[path].blank? && new[path].blank? && !later.include?(path) && paths.any? { _1.size > path.size && _1.first(path.size) == path } }
             .select { |path| old[path] != new[path] || later.include?(path) }
             .map do |path|
               Leaf.new(path:, before: old[path], after: new[path], hidden: hidden?(path), unknown: later.include?(path), added: disk_missing?(path, "before"), dropped: disk_missing?(path, "after"))
             end
      end
    end

    # A resource's values with each part its mask (sensitive_values) marks as "a hidden value".
    def self.masked(value, mask)
      case mask
      when true then HIDDEN
      when Hash then value.is_a?(Hash) ? value.to_h { |key, inner| [ key, masked(inner, mask[key]) ] } : value
      when Array then value.is_a?(Array) ? value.each_with_index.map { |inner, i| masked(inner, mask[i]) } : value
      else value
      end
    end

    private

    # The change's values and marks, with its disks keyed by what each is known by when every one can be told.
    def sides
      @sides ||= begin
        change = @change["change"].to_h
        ids = %w[before after].to_h { |side| [ side, disk_ids(change[side].to_h["disk"]) ] }
        %w[before after after_unknown before_sensitive after_sensitive].to_h do |name|
          value = change[name]
          next [ name, value ] unless ids.values.all? && value.is_a?(Hash) && value["disk"].is_a?(Array)

          known = ids.fetch(name.start_with?("before") ? "before" : "after")
          [ name, value.merge("disk" => value["disk"].each_with_index.to_h { |disk, i| [ known[i] || i, disk ] }) ]
        end
      end
    end

    # Each disk's volume file, or its label; nil when one has neither, two have the same, or a sensitive mark covers
    # what they are known by, so a hidden name is never part of a setting's.
    def disk_ids(disks)
      return [] if disks.blank?
      return nil unless disks.is_a?(Array) && disks.all?(Hash)
      return nil if %w[before_sensitive after_sensitive].any? { |side| marked(@change.dig("change", side)).any? { |path| path.empty? || (path.first == "disk" && (path.size < 3 || %w[label path].include?(path[2]))) } }

      ids = disks.map { _1["attach"] ? TerraformPlan.volume_path(_1["path"]) : _1["label"].to_s }
      ids if ids.none?(&:empty?) && ids.uniq.size == ids.size
    end

    # Whether the setting is of a disk that side doesn't have.
    def disk_missing?(path, side) = path.first == "disk" && path[1].is_a?(String) && !sides[side].to_h["disk"].to_h.key?(path[1])

    def read(side, path)
      return HIDDEN if hidden?(path)
      return LATER if side == "after" && under?(sides["after_unknown"], path)

      path.reduce(sides[side]) { |value, key| (value.is_a?(Hash) || (value.is_a?(Array) && key.is_a?(Integer))) ? value[key] : nil }
    end

    # Whether Terraform marks the setting, anything it is in or anything in it as sensitive, before or after.
    def hidden?(path)
      %w[before_sensitive after_sensitive].any? do |side|
        mask = sides[side]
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
