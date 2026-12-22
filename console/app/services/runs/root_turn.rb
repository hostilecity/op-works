module Runs
  # Who goes first on a tenant's root (INSTANCE-REBOOT, "Who goes first"): one advisory lock per root, held only for the
  # short transaction that decides. A reboot takes it when it is pressed and its run is created there (RebootRequest); an
  # apply takes it when its wait for CI ends, and either records its turn (runs.turn_roots) or parks because a reboot is
  # there first (Runs::ApplyJob#take_turn!); Back up now takes it too (Runs.back_up_now!). So of two at once, exactly one
  # is first, and the other sees it.
  #
  # Always taken before Runs.start_once!'s lock and after RequestLock's, never the other way round. An apply of several
  # roots (a move's three) takes them sorted, so two of them can't wait for each other.
  module RootTurn
    module_function

    # In the caller's transaction, until it ends. keys: the roots' (Tenants::Roots).
    def take(keys)
      Array(keys).map { Tenants::Roots.path(_1) }.uniq.sort.each do |path|
        Run.connection.execute(Run.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "root_turn:#{path}" ]))
      end
    end
  end
end
