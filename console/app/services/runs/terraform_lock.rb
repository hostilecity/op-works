module Runs
  # One apply at a time on a project's Terraform root (FR-S.1): a PostgreSQL advisory lock held for the apply, on the
  # worker's own connection. ApplyJob's concurrency limit already queues applies; this guard holds even if a second
  # worker or a manual retry slips past it. Terraform's state lock is the backstop behind both.
  module TerraformLock
    module_function

    # Yields while holding the lock, or raises Runs::Failure (locked) at once when another apply holds it.
    def hold(project)
      key = "terraform:#{project}"
      connection = ActiveRecord::Base.connection
      raise Runs::Failure.new("locked", "another apply holds the #{project} Terraform root") unless call(connection, "pg_try_advisory_lock", key)

      begin
        yield
      ensure
        release(connection, key, project)
      end
    end

    # A failed unlock is logged, never raised: raising here would hide how the apply itself ended (review R71-10). The
    # lock was lost only if the connection was replaced mid-apply, and then PostgreSQL released it with that session.
    def release(connection, key, project)
      Rails.logger.warn("[runs] the #{project} Terraform lock was not held at release") unless call(connection, "pg_advisory_unlock", key)
    rescue ActiveRecord::ActiveRecordError => e
      Rails.logger.warn("[runs] the #{project} Terraform lock could not be released: #{e.class}")
    end

    def call(connection, function, key)
      ActiveModel::Type::Boolean.new.cast(connection.select_value(ActiveRecord::Base.sanitize_sql([ "SELECT #{function}(hashtext(?))", key ])))
    end
  end
end
