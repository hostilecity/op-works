module Generated
  # Moves a VM whose instance file is hand-written into its project's tenant (ACCESS-SEGMENTS, ADR 0021 section 4):
  # tf-config/projects/<project>/instance_<name>_override.tf, a Terraform override file that sets only the module's
  # network_id to the tenant's port group. The console never edits a hand-written file (ADR 0004), and the six VMs from
  # before it all have one, so the move is a file of its own beside it, with the generated header. A VM whose file the
  # console generated is moved by writing that file again instead (InstanceFile, network tenant).
  #
  # Removing the VM by hand removes this file too: an override of a module that no longer exists fails the plan.
  class MoveFile
    PATH = %r{\Atf-config/projects/(?<project>[a-z0-9][a-z0-9-]{0,62})/instance_(?<name>[a-z][a-z0-9-]{0,61}[a-z0-9])_override\.tf\z}

    attr_reader :project, :name

    def self.path_for(project, name) = "tf-config/projects/#{project}/instance_#{name}_override.tf"

    def initialize(project:, name:)
      raise ArgumentError, "unknown project #{project.inspect}" unless Projects.vm.include?(project)
      raise ArgumentError, "name must be a lowercase DNS label" unless InstanceFile::NAME.match?(name.to_s)

      @project = project
      @name = name
    end

    def path = self.class.path_for(project, name)

    # It overrides the module instance_<name>.tf declares, and declares nothing of its own.
    def declarations = []

    def content = Header.wrap(body)

    def body
      <<~HCL
        # #{name} moved into its project's tenant (ACCESS-SEGMENTS, ADR 0021): its network card joins the tenant's port group.
        # The rest of #{name} is in instance_#{name}.tf, written by hand; remove this file with it.
        module "#{name}" {
          network_id = module.placement.tenant_network_id
        }
      HCL
    end
  end
end
