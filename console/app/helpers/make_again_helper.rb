# The way on from a change that failed with nothing to try again (QA-POLISH): the form it came from, filled in with what it
# asked for where that form can be. An instance's own dialogs fill themselves in from its last failed change (Retry).
module MakeAgainHelper
  # [ path, method ] or nil where no form makes that kind of change.
  def make_again(change)
    kind = change.kind
    return if change.checks_main? # Check and approve: the page leads to its Services tab already
    return [ vm_request_path(again: change.id), :post ] if kind == "request"
    return ([ tenant_path(change.tenant_key, tab: "settings", dialog: "add_rail", posture: change.tenant_rail.split("/").last), :get ] if change.tenant_step == "create") if change.tenant_rail
    return [ new_tenant_path(name: change.tenant_key, postures: Tenant.find_by(change_request: change)&.postures || Tenants::POSTURES.select { change.title[/\([^()]*\)\z/].to_s.include?(_1) }), :get ] if kind == "tenant" && change.tenant_step == "create"
    return ChangePage.new(change).tenant&.then { [ tenant_page_path(_1, tab: "access"), :get ] } if kind == "access"

    volume_again(change) || instance_again(change)
  end

  private

  def instance_again(change)
    instance = Instance.current.find_by(tenant: change.source_root || change.root, name: change.renamed_from || change.instance_name) or return
    path = case change.kind
    when "resize" then change.title.start_with?(ResizeRequest::GROW_TITLE) ? disks_tab_path(instance, dialog: "grow") : setting_dialog_path(instance, :resize)
    when "rename", "retire", "rebuild" then setting_dialog_path(instance, change.kind.to_sym)
    when "move" then setting_dialog_path(instance, :move, move_target: change.move_choice)
    when "rail_move" then setting_dialog_path(instance, :rail_move, rail: change.rail_to)
    when "volume_add" then disks_tab_path(instance, dialog: "add")
    when "volume_attach" then disks_tab_path(instance, dialog: "attach")
    when "services" then instance_path(instance, tab: "services")
    when "access_control" then access_tab_path(instance)
    end
    [ path, :get ] if path
  end

  def volume_again(change)
    action = { "volume_grow" => "grow", "volume_delete" => "delete", "volume_detach" => "detach" }[change.kind] or return
    volume = Volume.current.find_by(path: change.volume_path) or return
    return [ disks_path("#{action}_volume": volume.id), :get ] if volume.instance_name.nil? && action != "detach"

    instance = Instance.current.find_by(tenant: volume.tenant, name: volume.instance_name) or return
    [ action == "delete" ? disks_tab_path(instance) : disks_tab_path(instance, dialog: action, volume: volume.id), :get ]
  end
end
