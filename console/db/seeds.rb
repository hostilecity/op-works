# Records every console needs, whatever its environment: idempotent, so db:prepare (bin/setup, bin/docker-entrypoint) may
# run it on any database. A new database is loaded from schema.rb, which has no rows.

# The four legacy tenants (TENANT-RENAME, ADR 0023 point 7), as the rename's migration leaves an existing console's.
Tenant.ensure_legacy!
