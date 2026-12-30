# A change that puts an app online (ONLINE-ONE-CHANGE, FR-6.8, FR-6.9; OnlineRequest): a services change of the tunnel's instance, with
# the hostname's route, that has the app's sign-in in the same pull request and under the same approval, and the rules that let the
# tunnel reach the app (ChangeReach).
#
# files: the tunnel's instance's services file and its tunnel file, then the app's access-control file and, for the first in its
# tenant's root, that root's variables.tf, then the tenants' access files.
# online: { "tenant", "instance" => the app's, "hostname", "port", "scheme", "new_tunnel" => whether it makes the tunnel,
#           "sign_in" => { "allow", "session" } or nil for none, "signed_in_at" => when that was in place, or nil,
#           "exposes" => { "name", "ports", "protocol" }, the port that is exposed once its rules are applied, or nil }.
#
# Its order: the rules, the sign-in, then the tunnel and the hostname, so the hostname never answers before its sign-in is in place
# (Runs::SignInWork).
module ChangeOnline
  extend ActiveSupport::Concern

  included do
    validate :online_matches_files, if: -> { files_shaped? && (online.present? || sign_in_files.any?) }
    # Those that put this instance online and aren't done.
    scope :putting_online, ->(instance) { pending.where("change_requests.online ->> 'tenant' = ? AND change_requests.online ->> 'instance' = ?", instance.tenant, instance.name) }
  end

  def online? = online.present?

  def sign_in_files = kind == "services" && files_shaped? ? files.select { _1.key?("access_control") || _1.key?("tenant_root") } : []

  def signs_in? = sign_in_files.any?

  def signed_in? = signs_in? && online["signed_in_at"].present?

  # Main has the hostname and its sign-in, which isn't applied: it can only be finished.
  def sign_in_left? = merged? && signs_in? && !signed_in?

  def signed_in! = online["signed_in_at"] || update_columns(online: online.merge("signed_in_at" => Time.current.utc.iso8601))

  # The Terraform module of the app's sign-in.
  def sign_in_module = "module.access_control_#{online['instance']}"

  # The app itself, where it still is.
  def online_instance = online? ? Instance.current.find_by(tenant: online["tenant"], name: online["instance"]) : nil

  # Its rules are applied, so its port is exposed: as ExposeRequest does, and the same when it is done again.
  def expose_online!
    port = online.to_h["exposes"] or return
    instance = online_instance or return
    return if instance.port_exposures.exists?(name: port["name"])

    held = instance.port_exposures.create!(port)
    Audit.record(actor: Audit::SYSTEM, action: Audit::Actions::EXPOSURE_ADDED, target: held, changes: { "name" => held.name, "ports" => held.label, "change" => id })
  end

  private

  # What it says is what its files do: the route to the app at the hostname, and that hostname's sign-in, for the app alone.
  def online_matches_files
    said = online.to_h
    route = Array(files.first.dig("services", "services", ServiceCatalog::TUNNEL, "routes")).find { _1["hostname"] == said["hostname"] }.to_h
    signed = sign_in_files.filter_map { _1["access_control"] }
    roots = sign_in_files.filter_map { _1["tenant_root"] }
    fits = kind == "services" && tunnel_values && route.values_at("vm", "port", "scheme") == said.values_at("instance", "port", "scheme") && route["vm"].present? && said["sign_in"].present? == signed.one? && signed.size < 2
    fits &&= signed.all? { |file| file.values_at("tenant", "name") == said.values_at("tenant", "instance") && file["hostnames"].any? { |host| host["hostname"] == said["hostname"] && host.slice("allow", "session") == said["sign_in"] } }
    fits &&= roots.all? { |file| signed.any? && file.values_at("tenant", "file", "access") == [ said["tenant"], "variables.tf", true ] }
    errors.add(:online, "must be the route and the sign-in that its files write") unless fits
  end
end
