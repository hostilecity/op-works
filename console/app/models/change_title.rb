# A change's title as its page says it (CHANGE-PAGE), plainly and in three forms: Grow, Growing, Grew (Wording). Worked out from the
# kind and the files, and from the stored title for what only it says (which service is installed, which rule goes). The
# stored title itself stays as commits and pull requests have it.
class ChangeTitle
  def initialize(change)
    @change = change
    @name = change.instance_name
  end

  def now = (@now ||= plain)

  def doing = formed(:doing)

  def done = formed(:done)

  private

  # Each part of a joined title ("Allow lab into app; remove web's rule in app").
  def formed(tense)
    now.split("; ").each_with_index.map do |part, i|
      form = Wording.public_send(tense, part)
      i.zero? ? form : form.downcase_first
    end.join("; ")
  end

  def plain
    case @change.kind
    when "request" then "Create #{@name}"
    when "resize" then @change.grows_system_disk? ? "Grow #{@name}'s system disk" : "Resize #{@name}"
    when "rebuild" then "Rebuild #{@name}"
    when "retire" then "Retire #{@name}"
    when "volume_add" then "Add #{(name = stored[/\AAdd volume (\S+)/, 1]) ? "volume #{name}" : 'a volume'} to #{@name}"
    when "volume_attach" then "Attach #{(name = stored[/\AAttach (\S+) to /, 1]) ? "volume #{name}" : 'a volume'} to #{@name}"
    when "volume_grow", "volume_delete" then "#{@change.kind == 'volume_grow' ? 'Grow' : 'Delete'} volume #{File.basename(@change.volume_path, '.vmdk')}#{" on #{@name}" if @change.attached_volume?}"
    when "volume_detach" then "Detach volume #{@change.volume_name} from #{@name}"
    when "services" then services
    when "access" then access
    when "access_migrate" then "Move #{@change.files.first.dig('tenant_access', 'tenant')}'s rules together"
    when "tenant" then tenant
    when "deploy_key" then "#{@change.removes_key? ? 'Remove' : @change.replaces_key ? 'Replace' : 'Add'} #{@change.instance_name.presence || Tenants::Roots.label(@change.root)}'s deploy key"
    when "ssh_key" then @change.rotates_consoles_key? ? "Rotate the console's SSH key" : @change.removes_consoles_key? ? "Take the #{@change.files.first.dig('personal_keys', 'remove', 'name').to_s.sub('Console', 'console')} off main" : @change.removes_common_key? ? "Remove SSH key #{@change.files.first.dig('personal_keys', 'remove', 'name')}" : "#{@change.rotates_key ? 'Rotate' : 'Add'} SSH key #{@change.files.first.dig('personal_keys', 'add', 'name')}"
    when "tenant_root" then "Delete tenant #{Tenants::Roots.label(@change.root)}"
    when "move" then "Move #{@name} to #{@change.target_label}"
    when "rename" then @change.name_changes? ? "Rename #{@change.renamed_from} to #{@name}" : "Change #{@name}'s DNS name to #{@change.dns_to}"
    when "rail_move" then "Move #{@name} to the #{@change.rail_to} rail"
    when "tidy" then "Tidy up after moving #{@name}"
    when "revert" then "Undo moving #{@name}"
    when "put_back" then @change.puts_back_several? ? several : stored
    else stored
    end
  end

  def stored = @change.title.to_s

  # Without the tenants that it leaves out.
  def several
    kept = @change.put_back_kept.presence || @change.put_back_tenants
    kept.one? ? "Put #{Tenants::Roots.name_of(kept.first)} back as it should be" : PutBackSeveralRequest.title(kept.size)
  end

  def data_move = (@data_move ||= DataMovePage.new(@change, []))

  def services
    title = stored.delete_suffix(" in #{Tenants::Roots.label(@change.root)}")
    return "Bring #{@name}'s services up to date" if @change.checks_main?
    return data_move.cancel? ? "Cancel moving #{data_move.data} to #{data_move.from}" : "Move #{data_move.data} to #{data_move.to}" if @change.moves_data?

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
    return @change.tenant_step == "assign" ? "Finish setting up #{name}'s #{@change.tenant_rail.split('/').last} rail" : stored if @change.tenant_rail

    { "create" => "Create tenant #{name}", "assign" => "Finish setting up #{name}", "root" => "Prepare #{name} for instances", "drop" => "Remove #{name}'s rules and addresses",
      "remove" => "Delete tenant #{name}" }.fetch(@change.tenant_step, stored)
  end
end
