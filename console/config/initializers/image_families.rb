# A malformed config/image_families.yml, or one that drops a family still in use, stops the app (ADR 0020).
Rails.application.config.after_initialize { ImageFamilies.check! }
