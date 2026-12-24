module Runs
  # The volumes step's Ansible from inside a change's own run (VOLUME-DISKS part 3): before a Delete of an attached volume is
  # applied, or its Detach takes the disk off, ansible/volumes.yml with volumes_unmount, limited to the instance, unmounts the volume and drops its fstab
  # line. AnsibleWork's helpers, for the apply job, which opens the VM access credential itself (Runs::VolumeSequence).
  class VolumeAnsible
    include AnsibleWork

    def initialize(run:, credentials:, ssh_user:)
      @run = run
      @credentials = credentials
      @ssh_user = ssh_user
    end

    # Unmounts the volume called name on the instance, from the workspace's clone of main. Returns the play's Recap, or
    # nil when it printed none.
    # options: the script's --prove and --again (VOLUME-DELETE-ATTACHED).
    def unmount(log, workspace, tenant, instance, name, options: [])
      host = ansible_host(log, workspace, tenant, instance)
      playbook(log, workspace, host, {}, check: false, file: "volumes.yml", extra_vars: { "volumes_unmount" => name, **({ "volumes_unmount_options" => options } if options.any?).to_h })
    end

    # Mounts one volume, { "name", "unit" }, whatever the clone's instance file says of it: a Detach's, put back.
    def mount(log, workspace, tenant, instance, volume)
      host = ansible_host(log, workspace, tenant, instance)
      playbook(log, workspace, host, {}, check: false, file: "volumes.yml", extra_vars: { "instance_volumes" => [ volume ] })
    end

    # Why the last play didn't get into the instance, or nil when it did.
    def problem(instance) = @reach_problem && Runs::Reach.words(@reach_problem, instance)

    private

    def command(log, **options) = Runs::Command.new(log, on_tick: -> { @run.beat! }, **options)
  end
end
