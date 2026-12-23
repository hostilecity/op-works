module Generated
  # The moved blocks of a rename (INSTANCE-RENAME, ADR 0004): module.<old> is module.<new> from now on, in the same root and
  # the same commit, so Terraform keeps the VM, its record and its tunnel instead of making others. One ends each file a
  # rename writes that calls a module holding resources. The file's next write leaves it out, once the rename is applied.
  module Moved
    ADDRESS = /module\.[a-z][a-z0-9_-]{0,80}/
    # As written after a file's body: an empty line, then the block, alone at the file's end.
    BLOCK = /\nmoved \{\n  from = (?<from>#{ADDRESS})\n  to   = (?<to>#{ADDRESS})\n\}\n\z/

    # A file as it is on main but without its moved block, for a change that uses the old name again in that root:
    # Terraform refuses a module that a moved block says has gone.
    Dropped = Data.define(:path, :content) do
      def declarations = []
    end

    module_function

    def block(from, to) = "\nmoved {\n  from = module.#{from}\n  to   = module.#{to}\n}\n"

    # The module a file's moved block says to came from, or nil.
    def from(text, to)
      match = BLOCK.match(text.to_s)
      match[:from].delete_prefix("module.") if match && match[:to] == "module.#{to}"
    end

    # The generated file at path without its moved block, when that block moves away from one of the modules named; else
    # nil. Only a file as the console wrote it.
    def dropped(path, text, modules)
      match = BLOCK.match(text.to_s) or return nil
      return nil unless Header.state(text) == :intact && modules.include?(match[:from].delete_prefix("module."))

      Dropped.new(path:, content: Header.wrap(text.sub(/\A(?:#[^\n]*\n)+\n/, "").sub(BLOCK, "")))
    end
  end
end
