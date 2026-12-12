# network is the OPNsense project, never a VM project in config/console.yml (ADR 0016, review R129-4).
Rails.application.config.after_initialize do
  Projects.check!
  Tenants.check! # ACCESS-SEGMENTS: the posture ranges in config/console.yml
end
