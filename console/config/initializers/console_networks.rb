# A console.yml network modules/placement doesn't have fails at boot, not as a broken form or plan (R124-1, R124-5).
Rails.application.config.after_initialize { Generated::InstanceFile.networks }
