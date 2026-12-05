# One change at a time for requests, resizes and retires (review R89-6, R91-1): the form is checked again under a
# transaction-wide advisory lock, with whatever it remembered from the first check forgotten (reset_checks), so two at once
# can't take one name, the last of the capacity, or one instance. The database refuses a second pending change for one
# file too (index_change_requests_pending_per_file); that refusal becomes the form's error.
module RequestLock
  KEY = "vm_request.submit".freeze

  module_function

  # Yields inside the transaction; returns what the block returns, or nil when the form has errors.
  def hold(form)
    ChangeRequest.transaction do
      ChangeRequest.connection.execute(ChangeRequest.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", KEY ]))
      form.send(:reset_checks)
      raise ActiveRecord::Rollback unless form.valid?

      yield
    end || nil
  rescue ActiveRecord::RecordNotUnique
    form.errors.add(:base, "Another change for this instance was opened just now: open it from Activity, or try again.")
    nil
  end
end
