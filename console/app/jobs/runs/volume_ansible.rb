module Runs
  # The volumes step's Ansible from inside an apply run (VOLUME-DISKS part 3): before a Delete of an attached volume is
  # applied, ansible/volumes.yml with volumes_unmount, limited to the instance, unmounts the volume and drops its fstab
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
    def unmount(log, workspace, tenant, instance, name)
      host = ansible_host(log, workspace, tenant, instance)
      playbook(log, workspace, host, {}, check: false, file: "volumes.yml", extra_vars: { "volumes_unmount" => name })
    end

    private

    def command(log, **options) = Runs::Command.new(log, on_tick: -> { @run.beat! }, **options)
  end
end
