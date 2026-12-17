-- One database's tables and indexes for the PostgreSQL tab (SERVICE-TABS-POSTGRES), read by ansible/postgres_read.yml
-- in each of the app's databases, read-only. One line of JSON. Names and numbers only: no row's values. The console's
-- specs run this file against their database.
--
-- largest: the 6 biggest tables, with indexes. dead: tables over 20% dead rows (and at least 1,000, so a tiny table's
-- churn isn't news). unused: indexes with no scan since the statistics began, over 50 MB, that enforce nothing
-- (unique and primary keys do). bloat: B-tree indexes whose estimated bloat is over 30% and 10 MB, from the catalog's
-- statistics (the usual estimate, ioguide's btree_bloat), not a scan: nothing is created and nothing read in full.
WITH t AS (
  SELECT s.schemaname, s.relname, c.reltuples::bigint AS est_rows, pg_total_relation_size(s.relid) AS bytes,
         s.n_live_tup AS live, s.n_dead_tup AS dead,
         extract(epoch FROM s.last_autovacuum)::bigint AS autovacuum, extract(epoch FROM s.last_autoanalyze)::bigint AS autoanalyze
    FROM pg_stat_user_tables s JOIN pg_class c ON c.oid = s.relid
),
idx AS (
  SELECT n.nspname, ct.relname AS tblname, ci.relname AS idxname, ci.reltuples, ci.relpages,
         current_setting('block_size')::numeric AS bs,
         coalesce(substring(array_to_string(ci.reloptions, ' ') FROM 'fillfactor=([0-9]+)')::smallint, 90) AS fillfactor,
         CASE WHEN max(coalesce(st.null_frac, 0)) = 0 THEN 8 ELSE 8 + ((32 + 8 - 1) / 8) END AS hdr,
         sum((1 - coalesce(st.null_frac, 0)) * coalesce(st.avg_width, 1024)) AS datawidth
    FROM pg_index i
    JOIN pg_class ci ON ci.oid = i.indexrelid AND ci.relam = (SELECT oid FROM pg_am WHERE amname = 'btree') AND ci.relpages > 0
    JOIN pg_class ct ON ct.oid = i.indrelid
    JOIN pg_namespace n ON n.oid = ct.relnamespace AND n.nspname NOT IN ('pg_catalog', 'information_schema') AND n.nspname !~ '^pg_toast'
    CROSS JOIN LATERAL generate_series(1, i.indnatts) AS k(pos)
    LEFT JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = i.indkey[k.pos - 1] AND i.indkey[k.pos - 1] <> 0
    LEFT JOIN pg_stats st ON st.schemaname = n.nspname AND st.tablename = ct.relname AND st.attname = a.attname
   GROUP BY 1, 2, 3, 4, 5, 6, 7
),
est AS (
  SELECT nspname, tblname, idxname, relpages, bs,
         -- 8-byte alignment on 64-bit servers; 24-byte page header and 16 bytes of B-tree special space.
         coalesce(1 + ceil(reltuples / floor((bs - 16 - 24) * fillfactor / (100 * (4 + (hdr + 8 - CASE WHEN hdr % 8 = 0 THEN 8 ELSE hdr % 8 END
           + datawidth + 8 - CASE WHEN datawidth = 0 THEN 0 WHEN datawidth::int % 8 = 0 THEN 8 ELSE datawidth::int % 8 END))::float))), 0) AS est_pages
    FROM idx
)
SELECT json_build_object(
  'database', current_database(),
  'tables', (SELECT count(*) FROM t),
  'stats_reset', (SELECT extract(epoch FROM coalesce(stats_reset, pg_postmaster_start_time()))::bigint FROM pg_stat_database WHERE datname = current_database()),
  'largest', (SELECT coalesce(json_agg(json_build_array(schemaname, relname, est_rows, bytes, live, dead, autovacuum, autoanalyze) ORDER BY bytes DESC, relname), '[]')
                FROM (SELECT * FROM t ORDER BY bytes DESC, relname LIMIT 6) l),
  'dead', (SELECT coalesce(json_agg(json_build_array(schemaname, relname, live, dead, autovacuum, bytes) ORDER BY dead DESC), '[]')
             FROM (SELECT * FROM t WHERE dead >= 1000 AND dead > 0.2 * (live + dead) ORDER BY dead DESC LIMIT 10) d),
  'unused', (SELECT coalesce(json_agg(json_build_array(u.schemaname, u.indexrelname, u.relname, pg_relation_size(u.indexrelid)) ORDER BY pg_relation_size(u.indexrelid) DESC), '[]')
               FROM pg_stat_user_indexes u JOIN pg_index i ON i.indexrelid = u.indexrelid
              WHERE u.idx_scan = 0 AND NOT i.indisunique AND NOT i.indisprimary AND pg_relation_size(u.indexrelid) > 50 * 1024 * 1024),
  'bloat', (SELECT coalesce(json_agg(json_build_array(nspname, idxname, tblname, (bs * relpages)::bigint, (bs * (relpages - est_pages))::bigint,
                                                      round((100 * (relpages - est_pages) / relpages)::numeric, 1)) ORDER BY relpages - est_pages DESC), '[]')
              FROM (SELECT * FROM est WHERE relpages > est_pages AND (relpages - est_pages) / relpages > 0.3 AND bs * (relpages - est_pages) > 10 * 1024 * 1024
                     ORDER BY relpages - est_pages DESC LIMIT 10) b)
);
