# An instance on the internet, on its Overview, and the form that puts it there (ONLINE-ONE-CHANGE; mockups online-*.html).
module OnlineHelper
  # A public hostname that main leads to the instance: through which instance's tunnel, and who signs in. change: the one that brings it
  # online and isn't done yet, or nil.
  Online = Data.define(:hostname, :words, :change)

  def online_hostnames(instance)
    access, coming = AccessControl.new(instance), ChangeRequest.putting_online(instance).index_by { _1.online["hostname"] }
    InstanceService.where(state: "generated").where("jsonb_exists(services, ?)", ServiceCatalog::TUNNEL).flat_map do |row|
      live = TunnelRead.find_by(tenant: row.tenant, name: row.name)&.live_now
      Array(row.services.dig(ServiceCatalog::TUNNEL, "routes")).select { _1["vm"] == instance.name }.map { |route| Online.new(hostname: route["hostname"], words: online_words(access, route["hostname"], row.name, coming[route["hostname"]], live), change: coming[route["hostname"]]) }
    end.sort_by(&:hostname)
  end

  # Main's files say what is to be: a sign-in that wasn't applied isn't one, nor is a route that the tunnel doesn't serve. live: the
  # routes that it does, or nil when that isn't known (TunnelRead#live_now).
  def online_words(access, hostname, through, change, live)
    return "Not online yet" if change
    return "Not online: its route isn't in place" if live && live.none? { _1["hostname"] == hostname }

    goes = live&.find { _1["hostname"] == hostname }&.fetch("vm")
    return "Still goes to #{goes}: its new route isn't in place" if goes && goes != access.instance.name
    return "No sign-in, through #{through}" unless access.host(hostname)

    access.in_place?(hostname) ? "Sign-in by email, through #{through}" : "Its sign-in isn't in place"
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
