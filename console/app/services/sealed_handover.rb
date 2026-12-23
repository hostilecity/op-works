# Hands what a run read to the one web request that waits for it, kept nowhere in a readable form (SERVICE-TABS-DOCKER,
# ADR 0003): a container's logs. Action Cable can't carry it: in production every message of it is a row kept for a day.
#
# - The request (ask) makes a key pair for this one read, whose private half never leaves its memory, and starts the run
#   with the public one. It listens on a PostgreSQL channel of its own, on a connection of its own.
#   It listens before it starts the run, so nothing sent can be missed.
# - The worker (deliver) seals the text to that key (CredentialBox) and sends it with NOTIFY, in pieces, since one carries
#   8,000 bytes. NOTIFY writes no row, no WAL and no backup, but its queue is files on the database's disk, which keep the
#   sealed pieces until PostgreSQL reuses them. The key they need is gone by then.
# - The request holds a lock while it listens, which PostgreSQL frees with its connection. The worker reads and sends only
#   while it is held, so a request that died gets nothing and nothing is queued for it. A request that is alive but
#   doesn't read would let the queue grow, so past QUEUE_FULL nothing is sent either.
#
# Neither side logs the text or the private key. Errors carry neither.
module SealedHandover
  ASK = %r{\A\h{32}:[A-Za-z0-9+/]{43}=\z}
  # Below kamal-proxy's 30 seconds for a request.
  WAIT = 25
  LOOK_EVERY = 1
  # How long what a run sent may still take to arrive once the run has ended: next to nothing, but on a busy machine.
  LATE = 5
  MAX = 2.megabytes
  PIECE = 7_900
  # Of the queue's 8 GB.
  QUEUE_FULL = 0.01
  # A web process has three threads, and a wait holds one.
  AT_ONCE = 1

  class Busy < StandardError; end
  class Gone < StandardError; end
  class TooLong < StandardError; end

  @slots = SizedQueue.new(AT_ONCE)

  module_function

  # Yields the ask, a run's parameter; the block starts the run and returns a callable that says whether it can still
  # answer. Returns the text, or nil when none came.
  def ask(wait: WAIT)
    @slots.push(true, true)
    begin
      waiting(wait) { |ask| yield ask }
    ensure
      @slots.pop
    end
  rescue ThreadError
    raise Busy, "another read is waiting"
  end

  # Whether the request behind the ask still waits.
  def waiting?(ask) = with_connection { |connection| held?(connection, id_of(ask)) }

  # The worker's: raises Gone when nobody waits any more.
  def deliver(ask, text)
    raise TooLong, "too long to hand over" if text.bytesize > MAX

    id, key = ask.split(":", 2)
    sealed = CredentialBox.seal(text, context: context(id), to: OpenSSL::PKey.new_raw_public_key("X25519", Base64.strict_decode64(key)))
    pieces = Base64.strict_encode64(sealed).scan(/.{1,#{PIECE}}/o)
    with_connection do |connection|
      raise Gone, "nobody waits for it" unless held?(connection, id)
      raise Busy, "PostgreSQL's notification queue is filling up" if connection.exec("SELECT pg_notification_queue_usage()").getvalue(0, 0).to_f > QUEUE_FULL

      connection.transaction do
        pieces.each_with_index { |piece, index| connection.exec_params("SELECT pg_notify($1, $2)", [ channel(id), "#{index}:#{pieces.size}:#{piece}" ]) }
      end
    end
    true
  end

  def waiting(wait)
    id = SecureRandom.hex(16)
    key = OpenSSL::PKey.generate_key("X25519")
    with_connection do |connection|
      connection.exec("LISTEN #{channel(id)}")
      connection.exec_params("SELECT pg_advisory_lock(hashtextextended($1, 0))", [ channel(id) ])
      answering = yield "#{id}:#{Base64.strict_encode64(key.raw_public_key)}"
      sealed = receive(connection, clock + wait, answering)
      sealed && CredentialBox.open(Base64.strict_decode64(sealed), context: context(id), with: key)
    end
  end

  def receive(connection, deadline, answering)
    pieces = {}
    ended = nil
    loop do
      left = deadline - clock
      return nil if left <= 0

      payload = nil
      if connection.wait_for_notify([ left, LOOK_EVERY ].min) { |_, _, given| payload = given }
        index, count, piece = payload.split(":", 3)
        pieces[index.to_i] = piece
        return pieces.sort.map(&:last).join if pieces.size == count.to_i
      elsif ended then return nil if clock > ended + LATE
      elsif !answering.call then ended = clock
      end
    end
  end

  def held?(connection, id)
    connection.transaction { connection.exec_params("SELECT pg_try_advisory_xact_lock(hashtextextended($1, 0))::text", [ channel(id) ]).getvalue(0, 0) == "false" }
  end

  # A connection of its own, closed after: never one from the pool, which a transaction or another request may use, and
  # never through Active Record's log.
  def with_connection
    connection = ApplicationRecord.connection_db_config.new_connection
    yield connection.raw_connection
  ensure
    connection&.disconnect!
  end

  def id_of(ask) = ask.split(":", 2).first

  def channel(id) = "handover_#{id}"

  def context(id) = "handover:#{id}"

  def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  private_class_method :waiting, :receive, :held?, :with_connection, :id_of, :channel, :context, :clock
end
