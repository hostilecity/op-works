# LISTS-PHONE: compact rows on a phone

The owner found Tenants and Instances bland on a phone, everything blending together (2026-12-30), and picked compact rows (B) over cards led by their status (2026-12-31). Mockups: `docs/mockups/console/lists-phone-b-tenants.html` and `lists-phone-b-instances.html`.

Up to 960 px, where the menu is on top and the columns are gone. Wider, both lists stay as they are.

- **One box of rows,** each with its status's colour on its left edge: green for healthy, red, amber, blue for his approval, grey for off or under way. The words say it too. A row that needs a look is tinted.
- **A row:** its name and its status on one line; what more the status says; then one line of facts.
  - A tenant: its networks, its instances out of its places, its disk; then its places as blocks. The address range, vCPU, memory and public addresses are on its page.
  - An instance: its tenant (what runs on it instead, at the end, on its tenant's own page), vCPU, memory, disk, and Maintenance when it is in it. Its system and address are on its page.
- **The name opens the page, the status goes where it is acted on,** and an instance keeps its menu.
- **The page's buttons sit beside its title,** shorter: Create, Request, and Refresh as an icon.
- **A tenant's Instances tab** has the same rows (owner, 2026-12-31), without the tile and the system that its cards had. A legacy tenant's say the network each is on; moving out is on the instance's Settings tab.
