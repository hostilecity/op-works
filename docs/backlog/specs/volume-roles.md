# VOLUME-ROLES: catalog roles keep their data on a volume, postgres first

Implementation details for the GitHub issue with this key. Requirements: FR-7.3. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md).

## Scope

- `ServiceCatalog` gains a `volume` input type: one of the instance's volumes, by name.
- The postgres role takes `postgres_volume`; when set, its data directory is `/srv/<volume>/postgresql/<major>` and the role checks the volume is mounted before starting. It initializes an empty directory and adopts an existing one of the same major version; a different major version fails with a clear message.
- The instance page flags a volume no backup policy covers (FR-5.1's policies gain volume paths).
