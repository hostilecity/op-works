# Tenants (ADR 0021, ADR 0023): console.yml's posture ranges and console_vm, the projects: list gone, the legacy
# tenants' rows (made for the suite by spec/support/tenants.rb, after boot), and each legacy tenant's root folder where
# the repository is checked out (development and CI: the image has no tf-config/).
Rails.application.config.after_initialize do
  Tenants.check_config!
  Tenants.check! # ACCESS-SEGMENTS: the posture ranges in config/console.yml
  Tenants.check_rows! unless Rails.env.test? # spec/support/tenants.rb makes the rows after boot
  Tenants.check_roots! # warns only: any subset of the legacy roots boots (LEGACY-TENANT-DELETE)
end
