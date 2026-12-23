# REQUEST-STEPS: request an instance in four steps

Implementation details for the GitHub issue with this key. Requirements: FR-2.2, FR-4.1, FR-7.3, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21). The inventory is of main at `c17fb69a`; paths are under `console/app/` unless they say otherwise.

## What the owner asked and agreed to (2026-12-22)

**His words:** "When requesting a New instance and creating a volume and picking a service does that mean that the service will run on that volume". It doesn't. Then: "Perhaps then the services should be on the next step of a multi-step request form. Does that make sense".

**Proposed by the coordinator, and he answered "yes draw up the step form":**

1. **Instance:** tenant, name and size.
2. **Volumes:** add new ones, attach existing ones, or skip.
3. **Services:** pick them, and choose a disk for each one that stores data.
4. **Review:** everything on one page, including where each service's data will live, then submit.

- With a volume in the request, the disk must be chosen, instead of quietly being the system disk. With no volumes it isn't asked.
- Going back a step loses nothing, and problems show on the step they belong to.
- Nothing is created until he submits on Review, and it still needs his approval after that.
- Volumes and Services can each be skipped with one tap.

Every field and rule of today's form keeps its function. Only the layout and the disk choice change. The rest of this spec is chosen while designing, and isn't his wording.

## Question for the owner

1. **Docker is added by itself when Plausible or PostgreSQL needs it. Should it ask for a disk too?** Suggested: no. Its card says "Its files go on System disk", with Change, and Review says it again. The data of Plausible and PostgreSQL isn't in there: each has its own choice. Docker's part is mostly downloaded images and logs, which can still fill the system disk. If he picks Docker himself, it asks like any other service, because containers he runs may keep data there.

## Mockups

In `docs/mockups/console/`, each named `request-steps-*.html`:

| Screen | File |
|---|---|
| Instance, empty and filled | `instance`, `instance-filled` |
| Volumes, empty and filled | `volumes`, `volumes-filled` |
| Services, empty | `services` |
| Services after skipping Volumes | `services-skipped` |
| The disk not chosen, refused, chosen | `services-unmade`, `services-refused`, `services-filled` |
| Review, plain and with volumes and services | `review-plain`, `review` |
| Review with a problem on an earlier step | `review-problem` |
| Every other state, the step indicator on a phone included | `states` |

## How it works today

- **One page, one form.** `views/vm_requests/new.html.erb` posts everything to `VmRequestsController#create`. "Check" validates and draws the page again. "Open pull request" calls `VmRequest#submit!`. The posted page is the only place the values are kept: a reload asks to send the form again, and following a link loses everything.
- **The disk choice.** `_services_step.html.erb` draws `instances/_service_storage` only when `@request.volume_names.any?`, which is what the last post had. A volume just typed isn't there until the page is posted. The select starts on "System disk", whose value is blank, so the server can't tell "System disk" from "not chosen". `services_fit` (`models/vm_request.rb`) checks only that a named volume is in the request.
- **Placeable paths** (`type: volume`, always `fixed`): PostgreSQL's data directory, Docker's data root, Plausible's data (`ansible/roles/*/meta/console.yml`). The services file leaves one out when it is on the system disk ([VOLUME-ROLES](volume-roles.md)).
- **Dependencies.** `VmRequest#locked` adds what a ticked service needs. `service_picker_controller.js` shows it at once. Without JavaScript it shows after a post.
- **Links to the form:** three, each with only `?tenant=`: `instances/index.html.erb:17`, `tenants/show.html.erb:39`, `pages/overview.html.erb:8`. **No link prefills a volume**: Disks attaches one only to an existing instance.
- **Fixed tenant.** A `?tenant=` that can take an instance is shown as text, with a hidden `fixed`. "Choose another tenant" is a link that loses what was typed. One that can't is explained and nothing is chosen (`VmRequest.refusal`, `tenant_choices`). With no `?tenant=`, the first tenant that can is chosen.
- **DNS.** Zones come from Cloudflare's last passing check. One zone is chosen; with more, none is. `dns_preview_controller.js` shows `<name>-vm.<zone>`. The name is looked up in DNS, 3 seconds at most.
- **Capacity.** `Capacity#check` gives fits, past 80% (needs `accept_warning`), over, or no host totals.
- **A retired instance's name.** If its volumes were kept, the name is refused until all are attached "in step 3" (`name_is_free`). So a problem of the name is fixed on Volumes.
- **Releases.** `VmRequest#agent_releases` reads the fleet agent's releases, the latest first. With none, the agent is refused with the reason.
- **Backups.** PostgreSQL's card has one select (pg_dump weekly, daily or monthly, pgBackRest, None) and a time.
- **Secrets.** **No secret is ever typed in this form.** A `secret` input takes the name of a service secret set in Settings (`ServicesRequest.secret_problem`).
- **Submitting.** `submit!` validates, takes `RequestLock`, forgets what it remembered, validates again and calls `ChangeRequest.propose!`. No authenticator code is asked: approving asks for one.

## The build

### The steps are posted one by one, and kept on the server

Each step is its own page. Continue posts that step's fields; the server saves them in a **draft** and redirects (303) to the next page. Every page is a plain GET.

| Needed | One page, steps hidden by script | Values carried in hidden fields | A draft on the server (chosen) |
|---|---|---|---|
| Works without JavaScript | No: all steps show at once | Yes | Yes |
| Browser's Back | Needs script | Asks to send the form again | Works |
| Reload | Loses values (`no-store`) | Asks to send again | Works |
| Disk choice from the volumes just added | Built twice, script and server | Yes | Yes |
| A deploy between steps | Old page, new server | Works | Works |

The cost is one table and its cleanup.

**The draft** (`instance_drafts`): a random id, the operator, the values (JSON), which steps were reached and tried, a revision number, and the change it became.

- **Only its operator can open it.** Anyone else gets a 404. The id is in the address; no value ever is, and the log filters what is posted as today.
- **Only fields the form has are saved**, with today's limits.
- **A pasted password isn't kept.** A `secret` field whose text isn't a valid secret name isn't saved or shown again: "Type the secret's name, not its value."
- **It isn't an instance, a change or a hold.** It reserves no name, address or capacity, and isn't in Activity or the audit log.
- **Deleted a week after its last save**, by a daily job. There is no list of drafts: Request instance always starts a new one.

**Addresses.** `GET /instances/request?tenant=shop` redirects to `/instances/request/<id>/instance?tenant=shop` and writes nothing: the row is made by the first post, and its values then win over `?tenant=`. The others end in `/volumes`, `/services` and `/review`. A step not reached yet, or a draft that is gone, goes to Instance. The pages stay `no-store`, out of Turbo's cache (`turbo_exempts_page_from_cache`), and post outside Turbo as today.

**A deploy between steps.** The draft is read field by field: one the new release doesn't know is left out, and one it adds is empty and checked like any other. The migration only adds a table. For one release, `POST /instances/request` from a page opened before the deploy saves its values in a draft and opens Review. It never submits.

### Moving between steps

- **Continue** saves, checks this step, and goes on if it is fine. If not, the step shows its problems, at the first one. Later steps aren't checked yet.
- **Back, and any step in the indicator,** save what is typed and go there without checking. They are submit buttons, so nothing typed is lost. A step not reached yet isn't a button.
- **Skip** is Continue with nothing added. It says Skip while Volumes has no row and Services has nothing ticked. On Services the script changes the word; without JavaScript it says Continue, and still works with nothing ticked.
- **Edit and Fix** on Review open the step. The indicator goes straight back to Review; if a step between has a problem, it opens that one first.
- **Enter** presses Continue, never Back, a step or Remove: Continue is first in the form, as Check is today.
- **Cancel** on Instance goes back to the list or the tenant's page.

**The browser's Back button** goes to the page before, with the values last saved. It never asks to send a form again. What was typed since the last button press may be lost; the form's own Back keeps it. Add volume, Attach and Remove change the page in place by script, so one Back leaves the step. Without JavaScript each of those presses is one more Back. After sending, Back shows "web-1 was requested" with a link, and can't send twice (`states#r-sent`).

Tried in headless Chrome with a small test page: post, 303, `no-store` GET. Back never posted again and the saved values were there. Each posted Add volume did leave an entry, hence the script.

**Signed out between steps:** the draft is still there after signing in. Only the step being posted has to be typed again.

### Which step a problem belongs to

One list in `VmRequest` maps each error to its step, and a spec fails if an error has none.

| Step | Problems |
|---|---|
| Instance | Tenant, name, DNS zone, size, disk, over capacity, past 80%, no host totals, no image. A name whose volumes were kept in **another** tenant |
| Volumes | Rows, attached volumes. A name whose kept volumes are in **this** tenant: Instance lets it through, and Volumes offers to attach them all (`states#v-kept`) |
| Services | On the card it is about: inputs, secrets, disk, backups, releases. Instance access not set up is above the cards |
| Review | A move holding the tenant, no MAC address left, another change for the same file |

- **Volumes attached before the tenant was changed** stay, each with its problem, until removed.
- **Past 80%:** the yes counts for the size it was given for. Another size asks again.
- **Nothing shows when it fits.** Today's "Fits" card goes: Continue going on says it.

### The disk choice

- **Asked for each placeable path of a ticked service, when the request has a volume.** Radio buttons: System disk, then each volume with its size. None is chosen. The path shows under it once one is.
- **What is posted** is `system` or `volume:<name>`, never blank for the system disk. Blank is "not chosen", refused on Services and again at submit. The prefix keeps a volume named `system` apart. The services file doesn't change.
- **Docker added by another service** is on the system disk unless Change is pressed (the question above). Blank then means the system disk, and only then.
- **No volumes:** nothing is asked, and Review says "Data on System disk". A choice made earlier is dropped.
- **A volume removed after it was chosen:** the choice is empty again, with "data was removed. Choose again". It never falls back to the system disk by itself.
- **A volume renamed** keeps its choices: each row carries the name it was saved with.
- **A volume added after Services was filled:** its services are asked now. Review shows the problem if Services isn't opened again.
- **An attached volume** can be chosen like a new one. A role still adopts or refuses data already there, as today.
- **Installing on an existing instance** isn't changed: that dialog still starts on System disk.

### Review and submit

- Review runs every check when it opens. A section with a problem says it and has Fix; a short reason takes the button's place.
- It shows each service's disk and path, and each volume with the services on it, or "No service uses it".
- **Request instance** posts the draft's revision and the image shown. If either changed, Review is drawn again with a short line and nothing is sent.
- `submit!` keeps its order: check, `RequestLock`, forget, **check everything again**, `propose!`. The draft's row is locked in the same transaction and gets the change's id, so two presses or two tabs make one change. A refusal goes back to Review with the values kept.
- Then the change's page, as today.

### The words

- **Shorter cards.** A catalog entry gets an optional one-line `summary`; the marketplace keeps `description`.
- **Gone from the page:** the zones' check time, "written into the tenant's own root", volumes files, cloud-init, the fleet agent's token and pre-registration, "pull request". The image is on Review only, since it isn't a choice.
- **Kept, because they matter to the choice:** a volume keeps its data after a rebuild or retire; where data lives can't be changed later; outbound access a service needs, now only in a protected or private tenant; the DNS zone can't be changed later, shown under the select when there is more than one.
- "Attach them all in step 3" becomes the Volumes step's own line.

**Accessibility.** The indicator is an ordered list with `aria-current="step"`; done and problem are said in words, not by colour alone. Each page's title names its step. After a refusal, focus is on the first field with a problem, tied to its message. Each disk choice is a `fieldset` whose legend names the service for a screen reader. On a phone only the current step's name is drawn; the others are still read out, and each is 44 px to tap.

## Text the build changes

Not changed in the mockup pull request. In `docs/requirements.md`, FR-2.2 gains:

> - The form has four steps: Instance, Volumes, Services and Review. Volumes and Services can be skipped. Going back keeps what was typed, and nothing is requested until Review is submitted. (Owner, 2026-12-22)
> - When the request has a volume, each service picked that stores data asks which disk it goes on, with none preselected. Review shows where each service's data will live. (Owner, 2026-12-22)

If he agrees with the suggestion, one more sentence: "Docker added for another service goes on the system disk unless changed." `volume-roles.md` says "System disk (the default)" for Request instance too: it then says so for the install dialog only.

## Tests

- Every check in `spec/requests/vm_requests_spec.rb` and `vm_request_volumes_spec.rb` still holds, at its step and at submit.
- The disk: with a volume, not chosen is refused at Services **and** when posted straight to submit. System disk and each volume are accepted, a volume named `system` included. No volumes: not asked. Removed, renamed, added later. Docker added and Docker picked.
- Back, a step in the indicator, a refusal and a reload keep every value, an unfinished one included. A volume attached before a tenant change.
- A name taken, a tenant filled, a volume attached elsewhere and an image promoted between Review and submit: refused, nothing made. Two submits at once make one change.
- Another operator's draft is a 404. No value is in an address. A pasted password isn't in the draft, the page or the log.
- A draft with a field the release doesn't know, or missing one. A form from before the deploy opens Review and submits nothing.
- `GET` writes nothing. Drafts older than a week go.
- Without JavaScript: the whole request, Docker added after Continue included. In a browser: Back from each step, after Add volume and after sending; Enter; Skip's word.
- The built screens match the mockups at 1400 and 390 px.
