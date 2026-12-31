# REQUEST-STEPS: request an instance in four steps

Implementation details for the GitHub issue with this key. Requirements: FR-2.2, FR-4.1, FR-7.3, FR-S.6. Follows the [screen principles](../../mockups/README.md#screen-principles-owner-2026-12-21). The inventory is of main at `c17fb69a`; paths are under `console/app/` unless they say otherwise.

## Status

- **Built.** `InstanceDraft` keeps what the steps are given, `VmRequest` checks it (`check(step)`, `step_of`) and makes the change, `RequestReview` is what Review shows and its fingerprint, and `VmRequestsController` is the four pages.
- **To remove in the release after:** `POST /instances/request`, `VmRequestsController#create` and `InstanceDraft.from_one_page`, for pages open during the deploy.
- "How it works today" below is how it was before.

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

He approved the mockups the same day: "Looks great", in answer to "Do you approve the step form, with Docker asking for a disk too?"

## Answered

1. **Docker added because another service needs it asks for a disk too**, like any other service, whenever the request has a volume (2026-12-22). Docker keeps what it downloads, its logs, and the files of any app he later runs in it, unless that app is set up to keep them elsewhere. Its card says "Includes the files of apps you run in Docker."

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

**The system disk is asked only for a Custom size** (owner, 2026-12-23): a size from the catalog brings its own. The mockups were changed to match.

**No tenant is chosen for him** (owner, 2026-12-23), unless he opens the form from a tenant's page or a list of one tenant's instances.

**The hostname is one field, and new instances have no `-vm`** (owner, 2026-12-23). Asked "1. This design, labelled Hostname? 2. Drop -vm for new instances? The catch is still that a public app can't use the same name as an instance in the same domain.", he answered "yes looks good, go for it!" The field, the catch and what is refused: [HOSTNAME-FIELD](hostname-field.md). The mockups were changed to match.

**One line differs from the approved mockups:** Plausible's card says "Web analytics for your sites. Needs 2 GB of memory." The mockups leave out the memory, which matters to the choice.

## How it works today

- **One page, one form.** `views/vm_requests/new.html.erb` posts everything to `VmRequestsController#create`. "Check" validates and draws the page again. "Open pull request" calls `VmRequest#submit!`. The posted page is the only place the values are kept: a reload asks to send the form again, and following a link loses everything.
- **The disk choice.** `_services_step.html.erb` draws `instances/_service_storage` only when `@request.volume_names.any?`, which is what the last post had. A volume just typed isn't there until the page is posted. The select starts on "System disk", whose value is blank, so the server can't tell "System disk" from "not chosen". `services_fit` (`models/vm_request.rb`) checks only that a named volume is in the request.
- **Placeable paths** (`type: volume`, always `fixed`): PostgreSQL's data directory, Docker's data root, Plausible's data (`ansible/roles/*/meta/console.yml`). The services file leaves one out when it is on the system disk ([VOLUME-ROLES](volume-roles.md)).
- **Dependencies.** `VmRequest#locked` adds what a ticked service needs. `service_picker_controller.js` shows it at once. Without JavaScript it shows after a post.
- **Links to the form:** two, each with only `?tenant=`: `instances/index.html.erb` and `tenants/_header.html.erb`. Overview has none (owner, 2026-12-30). **No link prefills a volume**: Disks attaches one only to an existing instance.
- **Fixed tenant.** A `?tenant=` that can take an instance is shown as text, with a hidden `fixed`. "Choose another tenant" is a link that loses what was typed. One that can't is explained and nothing is chosen (`VmRequest.refusal`, `tenant_choices`). With no `?tenant=`, the first tenant that can is chosen.
- **DNS.** Zones come from Cloudflare's last passing check. One zone is chosen; with more, none is. The Hostname field shows the name and the domain together, and the record is `<name>.<zone>` ([HOSTNAME-FIELD](hostname-field.md)). The form doesn't look the name up in DNS: the worker asks Cloudflare when it proposes the request.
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

**The draft** (`instance_drafts`): a random id, the operator, the values (JSON), which steps were reached and tried, a revision number, the next row id, and the change it became.

- **Only its operator can open it.** Anyone else gets a 404. The id is in the address; no value ever is, and the log filters what is posted as today.
- **Only listed keys are saved:** tenant, whether it is fixed, name, zone, size, vCPU, memory, disk, the yes past 80%; each volume row's id with its name and size, or the volume it attaches; the services ticked, the inputs the catalog gives them, their disks, and the backup choice and time. Anything else is dropped. A text is at most 1,000 characters and the whole draft 32 KB: more is refused and nothing is saved.
- **A pasted password isn't kept** when its text can't be a secret's name (`ServiceCatalog::ENV_NAME`: capitals, digits and `_`). It isn't saved or shown again: "Type the secret's name, not its value." One made only of capitals and digits looks like a name, and would be saved as today's form shows it back.
- **It isn't an instance, a change or a hold.** It reserves no name, address or capacity, and isn't in Activity or the audit log.
- **Deleted a week after its last save**, by a daily job. There is no list of drafts: Request instance always starts a new one.

**Addresses.** `GET /instances/request?tenant=shop` redirects to `/instances/request/<id>/instance?tenant=shop` and writes nothing: the row is made by the first post, and its values then win over `?tenant=`. The others end in `/volumes`, `/services` and `/review`. A step not reached yet, or a draft that is gone, goes to Instance. The pages stay `no-store`, out of Turbo's cache (`turbo_exempts_page_from_cache`), and post outside Turbo as today.

**A deploy between steps.** The draft is read field by field: one the new release doesn't know is left out, and one it adds is empty and checked like any other. The migration only adds a table. For one release, `POST /instances/request` from a page opened before the deploy saves its values in a draft and opens Review. It never submits. Its volumes get ids by their place, and a service left on that page's quiet "System disk" counts as not chosen.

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

**Two tabs on one draft.** Every page carries the revision it was drawn with, and every button that saves posts it. If the draft has moved on, nothing is saved: the same page comes back (409) with what was typed, the new revision, row ids that no other tab can get any more, and "This request changed in another tab. Continue saves what is on this page." It is the one page that answers a post, since a redirect would lose what was typed. A page the browser brings back whole from its memory carries an old revision, so the script loads it again.

### Which step a problem belongs to

One list in `VmRequest` maps each error to its step, and a spec fails if an error has none.

| Step | Problems |
|---|---|
| Instance | Tenant, name, domain, size, disk, over capacity, past 80%, no host totals, no image. What a rename holds ([INSTANCE-RENAME](instance-rename.md)): its old and new name, a DNS name still in use, and a name another instance's backups are kept under. A name whose volumes were kept in **another** tenant |
| Volumes | Rows, attached volumes. A name whose kept volumes are in **this** tenant: Instance lets it through, and Volumes offers to attach them all (`states#v-kept`) |
| Services | On the card it is about: inputs, secrets, disk, backups, releases. Instance access not set up is above the cards |
| Review | A move holding the tenant, no MAC address left, another change for the same file |

- **Volumes attached before the tenant was changed** stay, each with its problem, until removed.
- **No sizes yet:** only Custom shows, with a link to add them. **Instance access not set up:** Services has no cards, only the reason, and Skip. **The Backup bucket or fleet-cmdb not set up:** on PostgreSQL's or the fleet agent's card, with a link and the way out.
- **Past 80%:** the yes counts for the size it was given for. Another size asks again.
- **Nothing shows when it fits.** Today's "Fits" card goes: Continue going on says it.

### The disk choice

- **Asked for each placeable path of every service in the request, when it has a volume.** One added because another needs it, Docker today, asks like one he picked. Radio buttons: System disk, then each volume with its size. None is chosen.
- **Without JavaScript,** a service added by a tick shows after Continue, with its choice still to make.
- **Each volume row has an id**, a number the draft gives it once and never again, also after the row is removed. New rows and attached ones both have one. A choice is saved by that id, never by the name, which can be blank, repeated, swapped between rows or used again. So a renamed volume keeps its choices, and a new volume with a removed one's name doesn't get them.
- **The saved choice is one of four:** not chosen, the system disk, a row, or a row that is gone (with the name it had, to say it).

| Choice | When the request is checked |
|---|---|
| Not chosen, with a volume in the request | **Refused:** "Choose where Plausible keeps its data" |
| Not chosen, with no volume | The system disk |
| System disk | Accepted |
| A row | Accepted |
| A row that is gone | **Refused:** "Volume shop-data was removed. Choose again" |

- Refused on Services, on Review and at submit. **A choice never moves to the system disk by itself,** also when the last volume goes: System disk is then the only answer, and it still has to be picked (`states#d-gone-last`).
- **No volumes, and no choice made before:** nothing is asked, and Review says "Data on System disk".
- **A volume added after Services was filled:** its services are asked now. Review shows the problem if Services isn't opened again.
- **At submit** a row's id becomes its name in the services file, which doesn't change: the system disk is still left out of it. An unknown id is refused.
- **An attached volume** can be chosen like a new one. A role still adopts or refuses data already there, as today.
- **Installing on an existing instance** isn't changed: that dialog still starts on System disk.

### Review and submit

- Review runs every check when it opens. A section with a problem says it and has Fix; a short reason takes the button's place.
- It shows each service's disk, and each volume with the services on it, or "No service uses it". No paths: "Mounted at" is on Volumes, and an installed service shows its path as today.
- **Request instance** posts the revision and a fingerprint of **everything Review shows**: tenant, hostname, the size with its vCPU, memory and disk, the image, volumes, services with their settings and disks, releases and backups. It is worked out again under the lock. If any of it differs, Review is drawn again with a short line, and nothing is sent.
- **A double press ends at the change, both times.** The draft is asked for its change (1) before the first check, (2) again if that check fails, since the first press may have just taken the name, and (3) under the lock, before anything is checked again. If it has one, the answer is that change's page, never "web-1 is already requested".
- `submit!` otherwise keeps its order: check, `RequestLock`, forget, **check everything again**, `propose!`. The draft's row is locked in the same transaction and gets the change's id. A refusal goes back to Review with the values kept.
- Then the change's page, as today.

### The words

- **Shorter cards.** A catalog entry can have a one-line `summary`; without one, the card shows its `description`, as the marketplace does. The lines come in a pull request of their own, merged once this is deployed: the releases before it refuse the field (`console/README.md`, Deploy). A service added for another says why instead: "Needed to run Plausible".
- **Plain names.** Backups are Weekly, Daily, Monthly, Continuous (pgBackRest) and None; the values posted don't change. A secret's field is "Password (name of a saved secret)".
- **Gone from the page:** the zones' check time, "written into the tenant's own root", volumes files, cloud-init, the fleet agent's token and pre-registration, "pull request". The image is on Review only, since it isn't a choice.
- **Kept, because they matter to the choice:** a volume keeps its data after a rebuild or retire; where data lives can't be changed later; outbound access a service needs, now only in a protected or private tenant; the domain can't be changed later, shown under the select when there is more than one.
- "Attach them all in step 3" becomes the Volumes step's own line.

**The indicator** has names and marks, no numbers: a tick for done, a filled ring for the current step, an empty ring for to do, and ! for a problem. On a phone, only the current name and small marks.

**Accessibility.** The indicator is an ordered list with `aria-current="step"`; done, to do and problem are said in words, not by colour alone. Each page's title names its step. After a refusal, focus is on the first field with a problem, tied to its message. Each disk choice is a `fieldset` whose legend names the service for a screen reader. On a phone the names not drawn are still read out, and each mark is 44 px to tap.

## Text the build changes

Not changed in the mockup pull request. In `docs/requirements.md`, FR-2.2 gains:

> - The form has four steps: Instance, Volumes, Services and Review. Volumes and Services can be skipped. Going back keeps what was typed, and nothing is requested until Review is submitted. (Owner, 2026-12-22)
> - When the request has a volume, each service that stores data, one added because another needs it included, asks which disk it goes on, with none preselected. Review shows where each service's data will live. (Owner, 2026-12-22)

`volume-roles.md` says "System disk (the default)" for Request instance too: it then says so for the install dialog only.

## Tests

- Every check in `spec/requests/vm_requests_spec.rb` and `vm_request_volumes_spec.rb` still holds, at its step and at submit.
- The disk: with a volume, not chosen is refused at Services **and** when posted straight to submit. System disk and each volume are accepted. No volumes: not asked. A volume added later: asked. Docker added by Plausible: asked, and refused when not chosen.
- **Docker, added by Plausible, put on a volume that is then removed:** refused on Services, Review and submit, with other volumes left and with none. The same for Plausible.
- Row ids: a rename keeps the choice; two rows swapping names keep theirs; a removed row's name used again doesn't bring its choice back; blank and repeated names don't mix up choices; an unknown id is refused.
- Back, a step in the indicator, a refusal and a reload keep every value, an unfinished one included. A volume attached before a tenant change.
- A name taken, a tenant filled or a volume attached elsewhere between Review and submit: refused, nothing made. An image promoted, a size changed in Settings, or another tab's save: Review again, nothing made.
- **Two presses at once, and one after the other: one change, and both end on its page.** Also when the second press's first check runs just after the first press took the name.
- An old revision on each step: nothing saved, what was typed still there, and the next press saves.
- Another operator's draft is a 404. No value is in an address. A pasted password that can't be a name isn't in the draft, the page or the log. An unlisted key isn't saved, and a draft over its size is refused.
- A draft with a field the release doesn't know, or missing one. A form from before the deploy opens Review and submits nothing.
- `GET` writes nothing. Drafts older than a week go.
- Without JavaScript: the whole request, Docker added after Continue included. In a browser: Back from each step, after Add volume and after sending; Enter; Skip's word.
- The built screens match the mockups at 1400 and 390 px.
