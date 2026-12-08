# network is the OPNsense project, never a VM project in config/console.yml (ADR 0016, review R129-4).
Rails.application.config.after_initialize { Projects.check! }
