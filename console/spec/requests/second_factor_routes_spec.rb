require "rails_helper"

# Every route that changes something either needs a second factor or is here with why not (CODE-DIALOG, FR-S.2), so a new
# one fails this spec until someone decides. Most open a change or a request, which does nothing until it is approved.
RSpec.describe "Which routes need a second factor" do
  # restore only when it replaces a database, and rebuild only without its backup.
  gated = {
    "change_requests" => %w[approve resume abandon], "disks" => %w[delete_volume], "images" => %w[promote], "instances" => %w[restore rebuild reboot stop start maintenance container_logs],
    "access_control" => %w[unprotect empty_list], "postgres" => %w[upgrade], "integrations" => %w[update], "service_secrets" => %w[create destroy], "deploy_keys" => %w[keep remove], "ssh_keys" => %w[keep remove finish_console stop_console remove_console_again], "sizes" => %w[update],
    "second_factors" => %w[verify create_recovery_codes]
  }
  open = {
    "opens a change, or a request for one, that waits for approval" => {
      "access_control" => %w[install protect policy add_bypass remove_bypass remove list], "disks" => %w[volume grow_volume], "instance_disks" => %w[grow grow_volume detach add attach move_data],
      "instances" => %w[install_service edit_service remove_service check_approve_services change_backups tunnel_route put_online rename resize retire move move_rail who_uses_postgres],
      "change_requests" => %w[plan_again revert tidy], "legacy_tenants" => %w[destroy], "tenant_access" => %w[change migrate], "tenant_networks" => %w[create destroy root add_rail drop_rail], "deploy_keys" => %w[create], "ssh_keys" => %w[create rotate rotate_console], "vm_requests" => %w[create update], "put_back" => %w[instance tenant]
    },
    # SSH-KEYS: a key that was never on an instance is shown, with who saved it, on the approval of each change that has it.
    "saves a public key with a request, which waits for its approval" => { "deploy_keys" => %w[request_key not_needed] },
    "ends or notes something, and starts nothing on an instance" => { "change_requests" => %w[reject dismiss power_checked retire_fleet_host], "tenant_networks" => %w[assign unassigned rail_unassigned] },
    "reads, checks or adds a copy" => {
      "instances" => %w[refresh refresh_runner refresh_repositories refresh_tunnel refresh_docker check_services check_backups check_reboot check_power test_restore sync_aliases], "postgres" => %w[refresh back_up_now], "integrations" => %w[test], "ssh_keys" => %w[read],
      "legacy_tenants" => %w[check], "images" => %w[create]
    },
    "runs again what was approved, or a restart or upkeep confirmed in its dialog" => { "deploy_keys" => %w[try_again], "ssh_keys" => %w[try_again take_off_again try_console_again], "instances" => %w[install_services rebuild_volumes restart_services restart_runner prune_docker], "change_requests" => %w[retry_rename], "disks" => %w[mount], "instance_disks" => %w[grow_filesystem remove_old_copy], "postgres" => %w[maintain] },
    "is the console's own list, and changes nothing outside it" => { "instances" => %w[expose unexpose choose_system], "instance_types" => %w[create update destroy] },
    "is the session's own, or sets up the authenticator itself" => { "sessions" => %w[destroy], "second_factors" => %w[enrol ask_again change_time_zone] },
    "has a credential of its own, or is gone" => { "deploys" => %w[pause resume], "old_paths" => %w[gone] }
  }
  names = ->(lists) { lists.flat_map { |controller, actions| actions.map { "#{controller}##{_1}" } } }

  it "lists each one once" do
    Rails.application.reload_routes_unless_loaded
    routes = Rails.application.routes.routes.reject { |route| route.internal || route.verb.blank? || route.verb == "GET" || route.path.spec.to_s.start_with?("/rails/") }
    changing = routes.map { |route| "#{route.defaults[:controller]}##{route.defaults[:action]}" }.uniq
    expect(names.(gated) + open.values.flat_map(&names)).to match_array(changing)
  end

  # The two of SecondFactorsController check in the action itself, under its locks.
  it "matches what the controllers declare" do
    declared = Rails.root.glob("app/controllers/*_controller.rb").flat_map do |file|
      file.read.scan(/^  require_second_factor "\w+", only: (?::(\w+)|%i\[([^\]]+)\])/).flat_map { |one, many| (many || one).split.map { "#{file.basename('_controller.rb')}##{_1}" } }
    end
    expect(declared + names.("second_factors" => gated.fetch("second_factors"))).to match_array(names.(gated))
  end
end
