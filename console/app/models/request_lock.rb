# One change at a time for requests, resizes and retires (review R89-6, R91-1): the form is checked again under a
# transaction-wide advisory lock, with whatever it remembered from the first check forgotten (reset_checks), so two at once
# can't take one name, the last of the capacity, or one instance. The database refuses a second pending change for one
# file too (index_change_requests_pending_per_file); that refusal becomes the form's error.
module RequestLock
  KEY = "vm_request.submit".freeze

  module_function

  # Takes the lock for the rest of the transaction the caller is in.
  def take = ChangeRequest.connection.execute(ChangeRequest.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", KEY ]))

  # What a change's own checks refuse and the form didn't foresee, as the form's error rather than an error page.
  def in_words(form)
    yield
  rescue ActiveRecord::RecordInvalid, Runs::Refused => e
    Rails.error.report(e, handled: true, source: "changes")
    form.errors.add(:base, "Nothing was changed: #{e.message.delete_suffix('.')}.")
    nil
  end

  # Yields inside the transaction; returns what the block returns, or nil when the form has errors. already: asked first,
  # under the lock: what this same request has made by now, if anything, which is then the answer (REQUEST-STEPS).
  def hold(form, already: nil)
    ChangeRequest.transaction do
      take
      made = already&.call
      next made if made

      form.send(:reset_checks)
      raise ActiveRecord::Rollback unless form.valid?

      yield
    end || nil
  rescue ChangeRequest::Held => e # a move holds one of its roots (TENANT-MOVE)
    form.errors.add(:base, e.message)
    nil
  rescue MacAddress::Exhausted => e # a request, or an instance's first rebuild (VOLUME-REBUILD)
    form.errors.add(:base, "#{e.message.upcase_first}: nothing was opened.")
    nil
  rescue ActiveRecord::RecordNotUnique
    form.errors.add(:base, form.respond_to?(:conflict_message) ? form.conflict_message : "Another change for this instance was opened just now: open it from Activity, or try again.")
    nil
  end
end
