# VOLUME-ROLES: catalog roles keep their data on a volume, postgres first

Implementation details for the GitHub issue with this key. Requirements: FR-7.3. Decision: [ADR 0017](../../decisions/0017-persistent-volumes.md).

## Status

- **Built** (PostgreSQL's data directory and Docker's data root, as the mockups show).
  - **Catalog:** an input `type: volume` is a placeable path, with `default_path` (on the system disk) and `folder` (on a volume). It is always `fixed` (set at install) and never required. Folders are unique across the catalog (`ServiceCatalog`). PostgreSQL's `data_volume` is `/opt/postgres/data` or `postgresql/17`; Docker's `data_root_volume` is `/var/lib/docker` or `docker`.
  - **Services file:** it records a placed path by the volume's name under the service (`postgres: { data_volume: data }`), and leaves the input out for the system disk.
  - **Inventory:** `ansible/inventory.py` refuses a name that isn't one of the volumes the instance file attaches. For every placeable path of a service on the host it gives `<role>_<input>_path`, so the roles never work a path out themselves.
  - **PostgreSQL:** on a volume, the role stops unless `/srv/<volume>` is mounted, makes `postgresql/` (root) and `17/` (999, 0700), adopts a cluster there only when its `PG_VERSION` is 17, and binds it as the container's data directory. The maintenance and restore plays measure the room where the data is. pgBackRest runs inside the container, whose data path doesn't change, so its `pg1-path` stays as it is.
  - **Docker:** on a volume, the role stops unless the volume is mounted and Docker isn't installed already with its data elsewhere. It sets `data-root` in `/etc/docker/daemon.json` before Docker is installed, keeping any other setting, and adds a `RequiresMountsFor=/srv/<volume>` drop-in so Docker starts at boot only once the volume is mounted.
  - **Install dialog:** a **Storage** section after Settings, for the service and what is added with it, shown only on an instance with volumes (owner, 2026-12-19). Each path has a select (System disk, then each volume) and the path it will use under it.
  - **Request instance:** its Services step shows the same selects for step 3's volumes.
  - **Edit:** shows the placement read-only ("Set at install"). The About card says where the data is, and a service whose only inputs are placements (Docker) has no Edit settings.
  - **Server checks:** an edit that changes a placement is refused (fixed), and so is any services change that changes an installed service's placement. A placement must name one of the instance's volumes, as its last plan recorded them.
  - **Disks:** the **Service data** column shows each disk's service paths by their catalog names. A system disk shows the paths not placed on a volume.
  - **Volume in use:** a Delete is refused while a placed path is on the volume (`Volume.users`). An input naming `/srv/<name>` or a path under it, from a file from before placement, still counts.
- **Not built:** the GitHub runner's work folder (named above as an example) isn't placeable yet. It would be one more `volume` input on its role.

## Scope

- `ServiceCatalog` gains a `volume` input type: one of the instance's volumes, by name.
- The postgres role takes `postgres_volume`; when set, its data directory is `/srv/<volume>/postgresql/<major>` and the role checks the volume is mounted before starting. It initializes an empty directory and adopts an existing one of the same major version; a different major version fails with a clear message.
- pgBackRest's `pg1-path` follows the data directory onto the volume (ADR 0018).

## Additions (ADR 0017 amendment; owner, 2026-12-19)

Mockups: [`services-v3-install-volumes.html`](../../mockups/console/services-v3-install-volumes.html), and the Services step of [`request-volumes.html`](../../mockups/console/request-volumes.html).

- **Placeable paths.** A catalog entry (`meta/console.yml`) lists its data paths, each a `volume` input with a label, its default path on the system disk and its folder on a volume. Examples: PostgreSQL's data directory (folder `postgresql/<major>`, as above), Docker's data root (default `/var/lib/docker`), the GitHub runner's work folder. Folder names are unique across the catalog, checked by its test.
- **Shared volumes.** A path placed on a volume is `/srv/<volume>/<folder>`, so several services can share one volume, each in its own folder. The role gets the path as a variable and creates its folder with its own owner and mode. A path left on the system disk keeps today's default, and nothing changes for today's installs.
- **Only at install.** The install dialog's Storage section, and the same inputs in Request instance's Services step, show each path with a dropdown: System disk (the default) and each volume with its mount point, and under it the path it will use. A dependency added with the service (Docker with PostgreSQL) shows its paths too. Editing an installed service shows the placement read-only; a services change that would change an installed service's path is refused on the server. Nothing is ever moved.
- The services file records each placed path by volume name under the service; a path not listed is on the system disk.

- **An instance with no volumes** shows no Storage section: every path stays on the system disk (owner, 2026-12-19).
- Moving a placed path later is MOUNT-MOVE, not this issue.
