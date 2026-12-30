module Runs
  # One apply at a time on a Terraform root (FR-S.1): a PostgreSQL advisory lock held for the apply, on the
  # worker's own connection. ApplyJob's concurrency limit already queues applies; this guard holds even if a second
  # worker or a manual retry slips past it. Terraform's state lock is the backstop behind both.
  module TerraformLock
    module_function

    # Yields while holding the root's lock, or raises Runs::Failure (locked) at once when another apply holds it. root: its
    # key; the lock is on its path (terraform:tf-config/projects/fleet), so a new and a legacy tenant of one name never
    # share one (TENANT-RENAME).
    def hold(root)
      key = Tenants::Roots.lock_key(root)
      connection = ActiveRecord::Base.connection
      raise Runs::Failure.new("locked", "another apply holds the #{Tenants::Roots.path(root)} Terraform root") unless call(connection, "pg_try_advisory_lock", key)

      begin
        yield
      ensure
        release(connection, key, Tenants::Roots.path(root))
      end
    end

    # A failed unlock is logged, never raised: raising here would hide how the apply itself ended (review R71-11). The
    # lock was lost only if the connection was replaced mid-apply, and then PostgreSQL released it with that session.
    def release(connection, key, path)
      Rails.logger.warn("[runs] the #{path} Terraform lock was not held at release") unless call(connection, "pg_advisory_unlock", key)
    rescue ActiveRecord::ActiveRecordError => e
      Rails.logger.warn("[runs] the #{path} Terraform lock could not be released: #{e.class}")
    end

    # Never from the query cache, which is on in a job: the same question asked twice would get the first answer, and the
    # second apply would run without the lock.
    def call(connection, function, key)
      sql = ActiveRecord::Base.sanitize_sql([ "SELECT #{function}(hashtext(?))", key ])
      ActiveModel::Type::Boolean.new.cast(connection.uncached { connection.select_value(sql) })
    end
  end
end
