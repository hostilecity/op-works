# MADE-PASSWORD: the console makes the database password

Implementation details for the GitHub issue with this key. Requirements: FR-4.3, AC-4.3, FR-S.5, FR-S.6. Decisions: [ADR 0003](../../decisions/0003-web-and-worker-split.md), as amended the same day. The owner chose this item of the console's audit on 2026-12-28, and approved the mockups that day (#661).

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
- **It is shown once,** in the answer to Install, with what else the app needs: host, port, user, database. It is held in memory for that one request, as a typed one is today.
- **The host is one that works.** The role publishes no port, so only a container on the same instance reaches the database, as `postgres`, on Kamal's network when the install names one, else on the database's own. The dialog says so, and never offers the instance's hostname. Once the role can listen for other instances, the dialog has to say that too.
- **It is nowhere else:** not in the address, the session, a notice, the change, the pull request, the audit log or a log. The page isn't cached, by the browser or by Turbo. Going back or loading it again doesn't show it.
- **Its name** comes from the app's user, such as `SHOP_DB_PASSWORD`. A name that is taken gets a number: a secret that exists is never replaced.
- **Use a saved secret** lists the names in Settings, Service secrets, in place of typing one. With none saved, only "Make one" is there.
- **The code** is asked for as for saving a secret today: once in 8 hours, and only once the install would go through.
- **No code, no password.** What makes it asks again whether this very request's code check passed. A way in that the check misses opens nothing.
- **Request instance** has the same choice on PostgreSQL's card. The password is made when Review is sent, never before: the draft only says that one is to be made. Review says "Password made for you, shown once".
- **Nothing takes the page away while it shows:** it doesn't follow the change live, Escape doesn't close it, and the address becomes the change's own. Done opens the change's page anew.
- **Its characters** are letters and digits, so it fits in a database address without escaping. At least 32 of them.

## What stays

- Settings, Service secrets, where nobody can read one back.
- **If it is lost,** one saves a new value there under the same name. The next services check finds that the database has another, and Check and approve sets it. The app then needs the new one too.
- **If the change is rejected,** the secret stays in Settings as one that nothing uses, with Remove, as today.
- **If the change fails,** the secret stays too, since Try again needs it. A new install would make another, under the next name, unless the saved one is chosen.
- PostgreSQL's settings after the install, the role, and the password of the database's own superuser, which is made on the instance and stays there.

## Tests

- The value is in the answer to Install and nowhere else: not in the database unsealed, the log, the session, the audit log or the files of the change. A second request doesn't have it.
- The web app can't open what it sealed.
- A refused install saves no secret. A taken name is never replaced.
- A saved secret works as today. Pictures at 1400 and 390 px.

## Two people, two tabs

- **The same install sent twice:** the second is refused, as the first one's change is open. It makes nothing and shows nothing.
- **Request instance sent twice:** the second opens the change that the first made, without the password. The page sends once however often its button is pressed.
- **A name that is saved at the same moment** is never replaced: the password gets the next one. So does a name that isn't saved but that an instance's services, or an open change, still have. Settings says who uses a secret by the same list.
- **No answer reaches the browser:** the change is open and the password can't be seen. One saves a new value in Settings, as when it is lost.

## Decided by the owner, 2026-12-28

1. **The console shows a password it made, once.** AC-4.3 says so.
2. **It is shown right after Install,** not once PostgreSQL is installed.
3. **The same on Request instance,** with the same choice.
