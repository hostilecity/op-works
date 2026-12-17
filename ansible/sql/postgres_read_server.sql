-- The server's facts for the PostgreSQL tab (SERVICE-TABS-POSTGRES), read by ansible/postgres_read.yml as the server's
-- superuser over the local socket, read-only. One line of JSON. A session's statement is shown with every literal,
-- comment and dollar-quoted body replaced by $n, here on the server, so no value ever leaves it: not in the play's
-- output, the run's log, the console's database or a page. The console's specs run this file against their database.
--
-- A session is [pid, database, application, state, seconds, statement, backend start (Unix time)]: End session names it
-- by all three of pid, database and start, so a pid reused since the read is never ended.
--
-- op_works.long_after: seconds a session must be idle in a transaction, or a query running, to be listed (default 300).
WITH settings AS (
  SELECT coalesce(nullif(current_setting('op_works.long_after', true), '')::int, 300) AS long_after
),
long AS (
  SELECT a.pid, a.datname, a.application_name, a.state, extract(epoch FROM a.backend_start)::bigint AS started,
         extract(epoch FROM clock_timestamp() - CASE WHEN a.state = 'active' THEN a.query_start ELSE a.state_change END)::bigint AS seconds,
         -- Comments go first (a value can sit in one); then the text is split on every literal, and each one's place
         -- takes $1, $2... in order. A quote or dollar quote left open (the text is cut at track_activity_query_size)
         -- takes the rest of the text with it.
         (SELECT left(string_agg(p.part || CASE WHEN p.n < p.total THEN '$' || p.n ELSE '' END, '' ORDER BY p.n), 300)
            FROM (SELECT s.part, s.n, count(*) OVER () AS total
                    FROM regexp_split_to_table(
                           regexp_replace(regexp_replace(left(a.query, 4000), '/\*.*?\*/', ' ', 'g'), '--[^\n]*', ' ', 'g'),
                           '[Ee]''(?:[^''\\]|\\.|'''')*(?:''|$)|[BbXxNnUu]?&?''(?:[^'']|'''')*(?:''|$)|\$[A-Za-z_0-9]*\$.*|(?<![$\w])\.?[0-9]+(?:\.[0-9]*)?(?:[eE][-+]?[0-9]+)?')
                         WITH ORDINALITY AS s(part, n)) p) AS statement
    FROM pg_stat_activity a, settings
   WHERE a.backend_type = 'client backend' AND a.pid <> pg_backend_pid()
     AND ((a.state LIKE 'idle in transaction%' AND a.state_change < clock_timestamp() - make_interval(secs => settings.long_after))
       OR (a.state = 'active' AND a.query_start < clock_timestamp() - make_interval(secs => settings.long_after)))
)
SELECT json_build_object(
  'version', current_setting('server_version'),
  'version_num', current_setting('server_version_num')::int,
  'started_at', extract(epoch FROM pg_postmaster_start_time())::bigint,
  'connections', (SELECT count(*) FROM pg_stat_activity WHERE backend_type = 'client backend'),
  'max_connections', current_setting('max_connections')::int,
  'data_checksums', current_setting('data_checksums'),
  'password_encryption', current_setting('password_encryption'),
  'databases', (SELECT coalesce(json_agg(json_build_array(datname, pg_database_size(oid)) ORDER BY datname), '[]')
                  FROM pg_database WHERE datallowconn AND NOT datistemplate AND datname <> 'postgres'),
  'sessions', (SELECT coalesce(json_agg(json_build_array(pid, datname, left(application_name, 63), state, seconds, statement, started) ORDER BY seconds DESC), '[]')
                 FROM (SELECT * FROM long ORDER BY seconds DESC LIMIT 20) l)
);
