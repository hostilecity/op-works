# Drift (P1-DRIFT, FR-1.2, AC-1.2): what the latest plan found different between git, state and vSphere, as a list of
# { kind, resource, setting, from, to }. kind is "outside" (changed in vSphere outside Terraform: state -> vSphere) or
# "unapplied" (in git, not applied yet: vSphere -> git). Values are kept only for settings the console names; any other
# differing attribute is kept by name alone, since some (a VM's extra_config) hold tokens.
class AddDriftToInstances < ActiveRecord::Migration[8.1]
  def change
    add_column :instances, :drift, :jsonb, null: false, default: []
    add_check_constraint :instances, "jsonb_typeof(drift) = 'array'", name: "instances_drift_is_array"
  end
end
