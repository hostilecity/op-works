# One step of a change, as the worker took it (CHANGE-STEPS, FR-S.6), written only by Runs::StepRecorder. It holds fixed
# names, a tenant's key (subject: whose step it is, where each tenant has one) and the numbers of its run's log lines,
# never text from a log or a plan.
#
# apply_run_id: the apply it is part of, its attempt. run_id: the run whose log it is in: that apply's own, or for a step
# that is a run of its own (state follows), that run's, nil while it isn't started. What such a step came to is its
# run's to say; and a step left running by a run that ended stopped with it. ChangeSteps reads both together.
class ChangeStep < ApplicationRecord
  STATES = %w[running done failed follows].freeze
  # In no order: ChangeSteps has each kind's.
  NAMES = %w[
    final_checks create_instance resize_instance delete_instance attach_volume shut_down grow_disk start_instance replace_instance unmount_volume detach_volume delete_disk
    uninstall_agent stop_tunnel remove_runner check_tunnel update_tunnel delete_tunnel update_services update_firewall allow_reach update_access save_list
    prepare_tenant host_network firewall_network tenant_rules remove_tenant_rules delete_firewall_network delete_host_network delete_tenant
    close_rules move_card open_rules connect release outbound_rules restart_instance new_address dns_name move_records tidy_up put_files_back release_hold put_back
    rename_instance rename_rules rename_hostnames rename_hostname
    copy_data stop_service copy_changes start_moved save_key drop_key
  ].freeze
  # The steps that are runs of their own, by the job type of each.
  FOLLOWS = { "check_volumes" => "volumes", "set_up_volume" => "volumes", "grow_filesystem" => "volumes", "grow_root" => "system_disk", "install_services" => "service_install", "restart_containers" => "services_restart",
              "assign_interface" => "tenant_assign", "unassign_interface" => "tenant_unassign", "put_key" => "ssh_keys", "take_key_off" => "ssh_keys" }.freeze
  # Why a step had nothing to do; that vSphere wouldn't restart an instance, which the owner then does by hand; or that a
  # step has no run of its own because another was going that may not do its work.
  NOTES = %w[was_off grown_already gone_already there_already no_rules restart_by_hand another_going].freeze

  belongs_to :change_request
  belongs_to :apply_run, class_name: "Run"
  belongs_to :run, optional: true

  validates :name, inclusion: { in: NAMES + FOLLOWS.keys }
  validates :state, inclusion: { in: STATES }
  validates :note, inclusion: { in: NOTES }, allow_nil: true

  STATES.each { |state| define_method(:"#{state}?") { self.state == state } }
end
