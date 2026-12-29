# An instance on the internet, on its Overview, and the form that puts it there (ONLINE-ONE-CHANGE; mockups online-*.html).
module OnlineHelper
  # A public hostname that leads to the instance: through which instance's tunnel, and who signs in.
  Online = Data.define(:hostname, :through, :by_email)

  def online_hostnames(instance)
    signed = AccessControl.new(instance).hosts.map(&:hostname)
    InstanceService.where(state: "generated").where("jsonb_exists(services, ?)", ServiceCatalog::TUNNEL).flat_map do |row|
      Array(row.services.dig(ServiceCatalog::TUNNEL, "routes")).select { _1["vm"] == instance.name }.map { Online.new(hostname: _1["hostname"], through: row.name, by_email: signed.include?(_1["hostname"])) }
    end.sort_by(&:hostname)
  end

  # Why it can't be put online, in the button's place: a few words, linked to where it is put right.
  def online_needs(form)
    return link_to("In change ##{form.open_change.id}", change_request_path(form.open_change)) if form.open_change

    cloudflare = Integration.for("cloudflare")
    return form.refusal if Integrations::Cloudflare.tunnel_refusal.nil?

    words = if !cloudflare.set_up? then "Set up Cloudflare first" elsif form.refusal.include?("lacks") then "Cloudflare needs a permission" else "Test Cloudflare again" end
    link_to words, edit_integration_path("cloudflare")
  end

  # Why By email is off, with the way to put it right where that is Cloudflare's.
  def online_no_email(form)
    check = Integrations::Cloudflare.access
    why, fix = if AccessControl.new(form.instance).refusal then return form.sign_in_refusal
    elsif check.nil? || check.missing.any? then [ "The Cloudflare token can't manage sign-ins.", "Add the permission" ]
    elsif !check.ready? then [ "Cloudflare can't send codes by email yet.", "See why" ]
    else return with_settings_link(form.sign_in_refusal)
    end
    safe_join([ why, link_to(fix, edit_integration_path("cloudflare"), class: "text-primary underline") ], " ")
  end

  def online_tunnel_options(form)
    options_for_select(form.tunnels.map { [ _1.new ? "A new one, on #{_1.instance.name}" : "#{_1.name}, on #{_1.instance.name}", _1.key ] }, form.tunnel&.key)
  end

  def online_list_options(form)
    options_for_select(form.lists.map { [ "#{_1.name}, #{pluralize(_1.members.size, 'address')}", _1.name ] } + [ [ "New list…", OnlineRequest::NEW_LIST ] ], form.allow)
  end
end
