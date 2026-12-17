-- Replace (ansible/restore.yml, SERVICE-TABS-POSTGRES): before the copy (:into) takes the original's (:db) name, it gets
-- the original's database-level owner, connection limit, grants and settings, which a restore of the database's contents doesn't carry.
-- Run as the server's superuser in the postgres database; every name is quoted with format('%I').
SELECT format('ALTER DATABASE %I OWNER TO %I', :'into', pg_get_userbyid(datdba)) FROM pg_database WHERE datname = :'db' \gexec
SELECT format('ALTER DATABASE %I CONNECTION LIMIT %s', :'into', datconnlimit) FROM pg_database WHERE datname = :'db' \gexec
-- The copy's grants become exactly the original's: none of its own, then each of the original's (its defaults when it
-- has never been granted: the owner's, and CONNECT and TEMPORARY for PUBLIC).
SELECT format('REVOKE ALL ON DATABASE %I FROM PUBLIC, %I', :'into', pg_get_userbyid(datdba)) FROM pg_database WHERE datname = :'into' \gexec
SELECT format('GRANT %s ON DATABASE %I TO %s%s', a.privilege_type, :'into',
              CASE a.grantee WHEN 0 THEN 'PUBLIC' ELSE quote_ident(pg_get_userbyid(a.grantee)) END, CASE WHEN a.is_grantable THEN ' WITH GRANT OPTION' ELSE '' END)
  FROM pg_database d, aclexplode(coalesce(d.datacl, acldefault('d', d.datdba))) a WHERE d.datname = :'db' \gexec
-- Settings for the database, and for a role in it. Each value is quoted as a literal, never passed as SQL; a list
-- setting (search_path and the like) is quoted element by element, split at commas outside double quotes, as its
-- stored text names each ("$user", public, "a,b").
SELECT format('ALTER %s SET %s = %s', CASE WHEN x.setrole = 0 THEN format('DATABASE %I', :'into') ELSE format('ROLE %I IN DATABASE %I', pg_get_userbyid(x.setrole), :'into') END,
              x.name, CASE WHEN x.name IN ('search_path', 'temp_tablespaces', 'local_preload_libraries', 'session_preload_libraries')
                           THEN (SELECT string_agg(quote_literal(CASE WHEN e LIKE '"%' THEN replace(substr(e, 2, length(e) - 2), '""', '"') ELSE e END), ', ' ORDER BY n)
                                   FROM regexp_matches(x.value, '"(?:[^"]|"")*"|[^,\s][^,]*', 'g') WITH ORDINALITY AS l(r, n), LATERAL (SELECT trim(r[1]) AS e) t)
                           ELSE quote_literal(x.value) END)
  FROM (SELECT s.setrole, split_part(c, '=', 1) AS name, substr(c, strpos(c, '=') + 1) AS value
          FROM pg_db_role_setting s JOIN pg_database d ON d.oid = s.setdatabase, unnest(s.setconfig) AS c WHERE d.datname = :'db') x
 WHERE x.name ~ '^[A-Za-z_][A-Za-z0-9_.]*$' \gexec
