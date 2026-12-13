# Tenants (ADR 0021, ADR 0023): console.yml's posture ranges and console_vm, the projects: list gone, and each legacy
# tenant's root folder where the repository is checked out.
Rails.application.config.after_initialize do
  Tenants.check_config!
  Tenants.check! # ACCESS-SEGMENTS: the posture ranges in config/console.yml
  Tenants.check_roots!
end
