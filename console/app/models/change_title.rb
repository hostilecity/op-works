# A change's title as its page says it (CHANGE-PAGE), plainly and in three forms: Grow, Growing, Grew. Worked out from the
# kind and the files, and from the stored title for what only it says (which service is installed, which rule goes). The
# stored title itself stays as commits and pull requests have it.
class ChangeTitle
  # The first word of a title, as what is happening and what happened. Another word stays as it is.
  FORMS = {
    "Add" => %w[Adding Added], "Allow" => %w[Allowing Allowed], "Attach" => %w[Attaching Attached], "Bring" => %w[Bringing Brought], "Bypass" => %w[Bypassing Bypassed],
    "Change" => %w[Changing Changed], "Create" => %w[Creating Created], "Delete" => %w[Deleting Deleted], "Edit" => %w[Editing Edited], "Finish" => %w[Finishing Finished],
    "Grow" => %w[Growing Grew], "Install" => %w[Installing Installed], "Move" => %w[Moving Moved], "Prepare" => %w[Preparing Prepared], "Protect" => %w[Protecting Protected],
    "Rebuild" => %w[Rebuilding Rebuilt],
    "Remove" => %w[Removing Removed], "Rename" => %w[Renaming Renamed], "Resize" => %w[Resizing Resized], "Retire" => %w[Retiring Retired], "Route" => %w[Routing Routed], "Save" => %w[Saving Saved],
    "Stop" => %w[Stopping Stopped], "Tidy" => %w[Tidying Tidied], "Undo" => %w[Undoing Undid]
  }.freeze

  def initialize(change)
    @change = change
    @name = change.instance_name
  end

  def now = (@now ||= plain)

  def doing = formed(0)

  def done = formed(1)

  private

  # Each part of a joined title ("Allow lab into app; remove web's rule in app").
  def formed(index)
    now.split("; ").each_with_index.map do |part, i|
      word, rest = part.split(" ", 2)
      form = FORMS[word.upcase_first]&.at(index) || word
      [ i.zero? ? form : form.downcase_first, rest ].compact.join(" ")
    end.join("; ")
  end

  def plain
    case @change.kind
    when "request" then "Create #{@name}"
    when "resize" then stored.start_with?("Grow ") ? "Grow #{@name}'s system disk" : "Resize #{@name}"
    when "rebuild" then "Rebuild #{@name}"
    when "retire" then "Retire #{@name}"
    when "volume_add" then "Add #{(name = stored[/\AAdd volume (\S+)/, 1]) ? "volume #{name}" : 'a volume'} to #{@name}"
    when "volume_attach" then "Attach #{(name = stored[/\AAttach (\S+) to /, 1]) ? "volume #{name}" : 'a volume'} to #{@name}"
    when "volume_grow", "volume_delete" then "#{@change.kind == 'volume_grow' ? 'Grow' : 'Delete'} volume #{File.basename(@change.volume_path, '.vmdk')}#{" on #{@name}" if @change.attached_volume?}"
    when "services" then services
    when "access" then access
    when "access_migrate" then "Move #{@change.files.first.dig('tenant_access', 'tenant')}'s rules together"
    when "tenant" then tenant
    when "tenant_root" then "Delete tenant #{Tenants::Roots.label(@change.root)}"
    when "move" then "Move #{@name} to #{@change.target_label}"
    when "rename" then @change.name_changes? ? "Rename #{@change.renamed_from} to #{@name}" : "Change #{@name}'s DNS name to #{@change.dns_to}"
    when "tidy" then "Tidy up after moving #{@name}"
    when "revert" then "Undo moving #{@name}"
    else stored
    end
  end

  def stored = @change.title.to_s

  def services
    title = stored.delete_suffix(" in #{Tenants::Roots.label(@change.root)}")
    return "Bring #{@name}'s services up to date" if @change.checks_main?

    case title
    when /\AServices on / then "Change services on #{@name}"
    when /\ABackups on / then "Change backups on #{@name}"
    when /\AChange (?<service>.+)'s settings on / then "Change #{Regexp.last_match[:service]} on #{@name}"
    when /\ARoute (?<host>\S+) to (?<vm>[^:\s]+):/ then "Route #{Regexp.last_match[:host]} to #{Regexp.last_match[:vm]}"
    else title
    end
  end

  # An access change beside a retire takes the retired instance's rules out.
  def access
    retired = stored[/\ARemove (\S+)'s access \(retired\)\z/, 1] || stored[/\ATake (\S+) out of .+ \(retired\)\z/, 1]
    retired ? "Remove #{retired}'s rules" : stored
  end

  def tenant
    name = Tenants::Roots.label(@change.tenant_key)
    { "create" => "Create tenant #{name}", "assign" => "Finish setting up #{name}", "root" => "Prepare #{name} for instances", "drop" => "Remove #{name}'s rules and addresses",
      "remove" => "Delete tenant #{name}" }.fetch(@change.tenant_step, stored)
  end
end
