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
      acquired = connection.select_value(ActiveRecord::Base.sanitize_sql([ "SELECT pg_try_advisory_lock(hashtext(?))", key ]))
      raise Runs::Failure.new("locked", "another apply holds the #{project} Terraform root") unless acquired

      begin
        yield
      ensure
        connection.select_value(ActiveRecord::Base.sanitize_sql([ "SELECT pg_advisory_unlock(hashtext(?))", key ]))
      end
    end
  end
end
