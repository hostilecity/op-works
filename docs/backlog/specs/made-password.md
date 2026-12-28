# MADE-PASSWORD: the console makes the database password

Implementation details for the GitHub issue with this key. Requirements: FR-4.3, AC-4.3, FR-S.5, FR-S.6. Decisions: [ADR 0003](../../decisions/0003-web-and-worker-split.md), unchanged. The owner chose this item of the console's audit on 2026-12-28. The mockups are for his approval.

Today one leaves the install to save a service secret, comes back and types its name.

## Drawn

| Page | What it shows |
|---|---|
| [`password-made.html`](../../mockups/console/password-made.html) | Installing PostgreSQL: the console makes the password, chosen at first |
| [`password-saved.html`](../../mockups/console/password-saved.html) | The same with a saved secret, picked from a list |
| [`password-once.html`](../../mockups/console/password-once.html) | After Install: the password, shown once, over the change's page |

## How secrets work today

- A service secret is typed once. The web app seals it to the worker's key (`ServiceSecret`, `CredentialBox`) and can't open it again. Only the worker can.
- The services file in git has the secret's name, never its value.
- The worker gives the value to Ansible through the environment, masked in the log. The PostgreSQL role sets it for the app's user when it doesn't match.
- The database publishes no port. An app on the same instance reaches it at `postgres`, on a Docker network they share. The app has its own copy of the password, in its own repository's secrets (ADR 0010).

## What changes

- **Make one:** Install makes a random password in the web app, seals it and saves it as a service secret, in one transaction with the change. The services file names it, as today. If the change is refused, no secret is saved.
- **It is shown once,** in the answer to Install, with what else the app needs: host, user, database. It is held in memory for that one request, as a typed one is today.
- **It is nowhere else:** not in the address, the session, a notice, the change, the pull request, the audit log or a log. The page isn't cached, by the browser or by Turbo. Going back or loading it again doesn't show it.
- **Its name** comes from the app's user, such as `SHOP_DB_PASSWORD`. A name that is taken gets a number: a secret that exists is never replaced.
- **Use a saved secret** lists the names in Settings, Service secrets, in place of typing one. With none saved, only "Make one" is there.
- **The code** is asked for as for saving a secret today: once in 8 hours.
- **Its characters** are letters and digits, so it fits in a database address without escaping. At least 32 of them.

## What stays

- Settings, Service secrets, where nobody can read one back.
- **If it is lost,** one saves a new value there under the same name. The next services check finds that the database has another, and Check and approve sets it. The app then needs the new one too.
- **If the change is rejected,** the secret stays in Settings as one that nothing uses, with Remove, as today.
- PostgreSQL's settings after the install, the role, and the password of the database's own superuser, which is made on the instance and stays there.

## Tests

- The value is in the answer to Install and nowhere else: not in the database unsealed, the log, the session, the audit log or the files of the change. A second request doesn't have it.
- The web app can't open what it sealed.
- A refused install saves no secret. A taken name is never replaced.
- A saved secret works as today. Pictures at 1400 and 390 px.

## Open, for the owner

1. **May the console show a password it made, once?** AC-4.3 says that a secret never appears in the browser after saving. Pick: yes, once, and AC-4.3 then says so. Otherwise nobody could give it to the app.
2. **When is it shown: at Install, or once PostgreSQL is installed?** Pick: at Install. It needs no wait, and the worker never has to send a secret back.
3. **The same on Request instance, whose PostgreSQL card asks for the same name?** Pick: yes, with the same choice and the same page after sending. It isn't drawn.
