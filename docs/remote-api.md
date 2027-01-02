# MindWheel remote API

The MindWheel app on a Mac can act as the server for MindWheel on a phone (Android and iPhone). Everything the phone does goes
through the Mac: the knowledge base, the tracker, sessions, meetings and voice. Turn it on in **Settings → Remote**.

## Connection

- One WebSocket over TLS: `wss://<host>:<port>/` (port 7878 unless changed).
- The Mac uses its own self-signed certificate. The phone **pins its SHA-256 fingerprint** (hex, lower case, of the
  certificate's DER bytes) from the pairing invite and refuses any other certificate. No certificate authority is
  involved, so it works on a LAN and over Tailscale alike.
- Hosts to try, in order, come in the invite: private LAN addresses, Tailscale addresses (100.64.0.0/10), the Mac's
  Tailscale MagicDNS name and its `.local` name. Try them in order with a short timeout; keep the one that answers.
- **Under load** (Mac 2026-12-18 and later): the Mac answers WebSocket pings and the `ping` method where they arrive,
  whatever else it is busy with, so use `ping` (not `state`) to check that a connection is alive, such as after the
  app comes back from the background or the network changed; an older Mac answers `ping` with `unknown_method`,
  which also proves it is alive. It works on at most 6 requests from one phone at a time; more wait their turn, in
  order, and `hello`, `state` and `ping` never wait. A slow request never closes the connection: it is answered
  when done, or with an error. Change events (`session.changed`, `factory.changed`, `index.changed` and the other
  `*.changed`) are coalesced: the first goes out at once, then at most one more per 0.3 seconds for the same id,
  carrying the latest data, so a session streaming its reply can't flood the phone. Don't fetch more on an event than
  the screen shows, and wait for one answer before asking the same again.
- **While MindWheel is busy** (Macs with the `waiting` feature): the Mac's network layer answers by itself what
  MindWheel itself is too busy to get to, so a phone stays connected however busy the Mac is (a factory's sessions
  streaming into a large window can hold MindWheel for seconds at a time).
  - A paired phone's `hello` or `state` that MindWheel hasn't answered within 2 seconds is answered with what
    MindWheel last answered, with `busy: true`. Connect as usual and show what you have; ask `state` with
    `fresh: true` (which always waits for MindWheel itself) in the background for the latest, with a long timeout.
  - While a phone's requests wait more than 4 seconds, the Mac sends `requests.waiting` every 5 seconds, until they
    are answered: `requests[]{id, method, seconds, started}` and `busy`. `started: false` means MindWheel hasn't got
    to it yet; `busy: true` means at least one hasn't been started. It counts as hearing from the Mac (the link is
    alive), so never close the connection for a slow answer while these come. Show a calm "MindWheel on the Mac is
    busy" where something waits on one with `started: false`, and keep waiting; the request still gets its answer.
  - An older Mac sends neither: there, a request that waits long with nothing heard may mean a dead link, so `ping`
    it before giving up on the connection.

## Pairing

The Mac shows a QR code (Settings → Remote → Show Pairing Code) holding:

```
kb://pair?v=1&hosts=192.168.1.5,100.101.2.3,mac.tail1234.ts.net&port=7878&fp=<sha256 hex>&code=123456&name=<Mac name>
```

The 6-digit code is valid for 10 minutes and for one phone. The phone connects and sends `pair`:

```json
{"id": "1", "method": "pair", "params": {"code": "123456", "name": "Pixel 9", "platform": "android"}}
```

The answer holds the device token, shown once. Store it in the phone's encrypted storage with the hosts, port and
fingerprint. Every later connection starts with `hello`:

```json
{"id": "1", "method": "hello", "params": {"token": "<device token>", "platform": "android"}}
```

`platform` (`android` or `ios`, optional on both) says what the phone can install. The Mac keeps it per phone and
sends deliveries for one platform only to phones of that platform; a phone that sends no `platform`
gets everything, as before.

`pair` fails with `bad_code` and a message to show when the Mac shows no code, the code has expired, or it is wrong.
After five wrong codes the code stops working and the Mac shows that pairing failed; the user shows a new code. The
Mac shows "<name> paired" with the `name` the phone sent, so send the device's model name ("Pixel 10").

Removing the phone in Settings → Remote closes its connection and invalidates the token (answer `unauthorized`:
pair again). Renaming it on the Mac changes nothing for the phone.

The Mac restarts its listener by itself when it fails (port in use, no network) and when the network changes, so a
connection can drop; reconnect with `hello` and a short backoff (1 s, 2 s, 5 s, then every 10 s) while the app is open.

## The MindWheel's name

Every MindWheel has a name its owner sets (Mac: Settings → Remote → This MindWheel; a desktop shell: the
`mindwheel.name` setting, engine-host.md), such as "Acme build server"; unset, it is "<owner's first name>'s
MindWheel" ("Anna's MindWheel", "Mads' MindWheel"), or the computer's name when the owner has no name. It comes as
`title` (Macs 2026-12-23 and later; older ones send none: use `name`) in `hello`/`state`, `join.challenge`, the
`join` answer, the nearby announcement's TXT, invite links, the tailnet pairing line and `network.nearby`. `name`
stays the computer's name ("Anna's MacBook Pro").

- Call the MindWheel by `title` wherever the phone names it: the switcher and top bar, the offline overlay (the
  `title` above what it says about the computer), notifications, other people's MindWheels, and with its owner's
  name (`owner.name`) beside it wherever more than one MindWheel can show ("Acme build server · Anna's · on Studio").
  Use `name` where the computer itself is meant ("Start MindWheel on <name>", "Runs on <name>").
- The switcher lists every MindWheel the phone knows, each with its `title`, whose it is and the computer, whether it
  is online, and which one the phone is on; one tap switches. It also offers adding (pairing) another, and lists the
  other people's MindWheels joined before.
- Keep the last `title` and `owner.name` with the pairing, so the switcher can name a MindWheel that is offline.
- When the owner renames it, the Mac sends `projects.changed`; ask `state` again (as for any `projects.changed`),
  which brings the new `title`.
- Push notifications carry it as `aps.alert.subtitle` and the MindWheel's id (`mindwheel`, the first 16 hex digits of
  its certificate's fingerprint) beside `route` and `id`: a tap first switches to that MindWheel.

## Only the selected scope

The phone shows only what belongs to the scope (project) it has selected, on the MindWheel it is on: sessions,
factories, pull requests, reviews, facts to approve, test targets and builds, meetings, reminders, statistics, the
Build rows and their badges, Needs you and notifications. Every list keeps to it; "all" shows only where the user picked a scope that shows everything
(the Overview of a whole knowledge base).

- **What a scope shows.** `hello`'s `scopes[]` say it (Macs 2026-12-23 and later): `shows[]`, the scope ids whose
  sessions, factories, pull requests and builds show while it is selected (itself and the scopes it includes, such
  as Mobile showing Android and iOS; a project-wide scope its project), or `all: true` for a scope that shows
  everything. Older Macs send neither: take a project-wide scope's project, and any other scope alone.
- **Pass `scope`.** `sessions.list`, `facts.pending`, `calendar.upcoming`, `app.structure`, `factories.status`,
  `stats.summary`, `test.status`, and the `prs.list`, `prs.reviews`, `sessions.list`, `outside.list`,
  `reminders.list` and `stats.summary` actions take `scope`; with it, the Mac answers only what that scope shows. Left out, they list every
  scope's (older Macs ignore it and always do: keep on the phone what `shows[]` lists, by each item's `scope`,
  `project` for reviews; an older Mac's statistics can't be split, so they stay the whole MindWheel's).
- **Reminders.** A reminder belongs to the scope its `scope` names (`project` in its file): it shows where that scope
  shows. One with no scope (most from email and the morning routine), or one whose scope no longer exists, shows only
  where everything shows: with no scope chosen or the Overview of a whole knowledge base. The Reminders row of
  `app.structure` counts the same. Make a reminder with the chosen scope as its `scope`, so it shows where it was made.
- **Statistics.** `stats.summary` with `scope` counts what that scope shows: sessions where they show (so a Plan
  session with no project counts in every scope), messages and answers in those sessions, a factory item and its
  questions by the item's scope, pull requests merged by their repository's scope (else by the session that noticed
  the merge), builds by their scope.
- **Testing.** `test.status` for a scope that shows others (the Overview, a project-wide or combined scope) lists
  the targets of the scopes in it that build on their own, as the Mac's Test page offers them, each with its own
  `scope`, and the builds of every scope it shows; `scopes[]` (and `all`) say whose builds the answer lists, so a
  build of one of them it doesn't list any more is gone. Pass the target's `scope` to `test.deliver` and `test.stop`
  (the Mac also finds a part's target from the bigger scope). Older Macs list only what is set up under the scope
  itself and its own builds: there, take `scopes[]` as just the scope.
- **Sessions with no scope.** A Plan session with no project shows in every scope (it isn't about any); a Build
  session with no scope only where everything shows. The overview session goes with the scope it oversees.
- **Events say whose they are.** `session.changed` has `scope`, `factory.changed` has `scopes[]`, `test.delivery`
  has `scope`: one of a scope the phone doesn't show changes nothing on screen and isn't announced.
- **Several MindWheels and instances.** A request belongs to the MindWheel (and instance) the phone was on when it
  was made: one still waiting when the phone switches fails rather than going to the next one, and its answer is
  never kept for the next. The phone keeps its scope per instance, so switching back finds it again.

## Starting MindWheel from the phone

When the user allows it on the Mac (Settings → General → In the Background, or the last onboarding step), a small
launcher on the Mac starts MindWheel when a paired phone asks, even after MindWheel was quit. It runs only while the
Mac is awake and the user is logged in. `hello` says whether it is on: `launcher{port}` (the WebSocket port + 1,
7879 by default), or null when it is off; keep the last value per Mac, and forget it on null.

When the phone can't reach the Mac and has a launcher port, offer "Start MindWheel on <Mac name>". Asking is plain
TCP to the same hosts as the WebSocket (in the same order, a short timeout each), one line each way, UTF-8, ending
in `\n`:

1. Mac: `MINDWHEEL <version> <nonce>` (`version` 1 or 2; `nonce` 32 hex characters, new for every connection).
2. Phone, within 10 seconds: `START <proof>`, where `proof` = SHA-256 in lower-case hex of `tokenHash + nonce`,
   and `tokenHash` = SHA-256 in lower-case hex of the device token (both as UTF-8 text, joined without a space).
   The token itself never goes over this connection. A version 2 launcher also takes `RESTART <proof>`.
3. Mac: `OK started` (MindWheel is starting, in the background), `OK running` (it was running already, after
   `START`), `OK restarted` (after `RESTART`: the running MindWheel was stopped and started again) or `NO` (not a
   paired phone, the launcher is off, or a version 1 launcher was asked to restart). Then it closes.

After `OK`, connect as usual with the backoff above; MindWheel needs a few seconds to start. Nothing answering on the
launcher port means it is off, the Mac sleeps or it can't be reached: say so in the layout, never as a toast.

## Restarting MindWheel from the phone

When MindWheel on the Mac misbehaves (a build that never ends, testing that keeps failing until MindWheel is
restarted, a Mac that stops answering), the phone can restart it. Offer "Restart MindWheel on <Mac name>" under
Test's troubleshooting and wherever the Mac doesn't answer.

1. Connected and answering: `app.restart`. The answer comes first; then MindWheel quits and opens again by itself
   within a few seconds (in the background, as it was). Treat the dropped connection like an instance switch:
   "Restarting…", reconnect with the backoff, give up after a minute.
2. Not connected, or `app.restart` gets no answer within 8 seconds (MindWheel hangs): when `hello` gave a
   `launcher`, ask it with `RESTART <proof>` as above. It stops MindWheel (forcing it after 10 seconds) and starts
   it again. Only a version 2 launcher can; with version 1, say to restart MindWheel on the Mac.

| Method | Params | Result |
|---|---|---|
| `app.restart` | `force?` | `restarting` (true: it restarts once this answer is out). False with `reason` when the Mac has unsaved changes (an entry being edited): show `reason` and offer "Restart anyway", which sends `force: true` and loses those changes. Sessions that are working stop, as when MindWheel quits; they carry on when sent a message |

## Updating MindWheel from the phone

The phone can update MindWheel on the Mac to the newest release on its release feed (the same `releases.json` the
Mac's own MindWheel → Check for Updates… reads) and see it through to the end. Only the owner can (paired phones and
the owner's own MindWheels); other people's MindWheels get `forbidden`. Offer it where the phone shows the Mac's
version, when `hello.features` has `update`.

1. `app.update.check` looks at the feed now. Show `running` and, when `available`, `latest.version`, its `title` and
   `notes[]` (with a Beta mark when `beta`), and "Update and Restart". When `canInstall` is false, show `reason`
   instead of the button (a development build, no download it can check for this platform, a copy that can't replace
   itself, a version whose signature was refused). A check that can't reach the feed fails with `failed` and a
   message to show. When `state` isn't `idle` an update runs already: show its `progress` (as the event below) and
   no button.
2. Ask first ("Update MindWheel on <Mac name> to <version>? It restarts when it's done; working sessions stop."),
   then `app.update.install` with `version` = `latest.version`. It answers `{started: true, version}` at once and
   works on: download, check, install, restart, as the Mac's own update sheet does (which shows the same progress
   on the Mac). A second call while one runs answers the same and starts nothing. A version that isn't the newest
   any more fails with `bad_params` (check again); one it can't install with `unavailable` and the reason.
3. `app.update.progress` events go to every connected phone, also for an update started on the Mac:
   `{version, phase, fraction?, message}`. `phase` is `downloading` (with `fraction` 0…1 once the size is known),
   `verifying`, `installing`, `restarting` or `failed`. Show a progress bar with `message` under it, in the layout.
   `failed` ends it: show `message` (in plain words, e.g. unsaved changes on the Mac, a download that didn't match its
   checksum, a refused signature) with "Try Again", which checks again.
4. After `restarting` the connection drops. Treat it like `app.restart`: "Restarting…", reconnect with the backoff
   (MindWheel comes back on the same port with the same certificate and paired phones), give up after two minutes.
   Once `hello` answers, compare `hello.appVersion` with the version being installed: the same → "Updated to
   <version>"; still the old one → "MindWheel restarted without updating", with "Try Again".

| Method | Params | Result |
|---|---|---|
| `app.update.check` | | `running` (MindWheel's version, as `hello.appVersion`), `available` (bool), `latest` (`{version, title?, notes[], beta}` when a newer release is out, else null), `canInstall` (bool), `reason?` (why not, when false), `state` (`idle`/`downloading`/`installing`/`restarting`), `progress?` (the last `app.update.progress` while one runs) |
| `app.update.install` | `version` | `{started: true, version}`; see above |

The same two are actions (`action.run`, Settings): `app.update.check` (read) and `app.update.install` (destructive,
so `action.run` asks to confirm first; the method doesn't, the phone asks itself).

## Signing Claude in again

Claude Code's login on the Mac can run out ("this login reached its time limit and cannot be renewed") or be
refused. Every session and factory then fails at once, so the Mac treats it as one condition for all of MindWheel,
and the phone can sign Claude in again without the Mac's screen (Mac 2026-12-23 and later, `hello.features` has
`claudeSignIn`; older Macs answer `unknown_method`, and their sessions show Claude Code's raw error).

- While it holds, `claude.signIn.get` (and `hello`/`state` `claudeSignIn`) says `needed: true`, with `headline`
  ("Claude needs you to sign in again", or "Claude refused MindWheel's sign-in" when it wasn't a login that ran out),
  `reason` (Claude Code's error in a line), `since` and `sessions[]{id, title, factory?}` (the sessions that failed for
  it: they carry on by themselves once signed in). Show one item for it, first under Needs you on Home in every
  mode, not one per session. Factories start nothing new meanwhile; their cards say "Waits for you to sign in to
  Claude again".
- A session that failed for it has `needsSignIn: true` in `sessions.list` and `session.get`, and its error item says
  what to do instead of Claude Code's words ("Claude's sign-in has run out, so this didn't run. Sign in again from
  MindWheel and it carries on by itself."), once for as many turns as fail in a row. Show the sign-in card under that
  error instead of Try Again (`canRetry` stays true for older phones).
- Signing in runs `claude auth login` on the Mac, which keeps the login in Claude Code's own place (the Keychain), so
  the user's terminal `claude` is signed in again too. No token goes to the phone or is kept by MindWheel; only the
  sign-in page's one-time answer (a code) passes through, and it is worthless without the Mac's process that asked
  for it.
  1. `claude.signIn.start`: `phase` goes `starting`, then `waitingForCode` (a `claude.signIn.changed` event says so;
     it takes a second or two) with `url`, the sign-in page that ends on a code to paste, and, from Macs as of
     2026-12-23, `browserUrl` and `callbackPort`: the page `claude auth login` hands a browser, which ends on its own
     listener on the Mac, `http://localhost:<callbackPort>/callback`. A Windows engine sends only `url`. From a phone
     the Mac's own browser stays shut.
  2. **One button** (with `browserUrl` and `callbackPort`): the phone listens on `127.0.0.1:<callbackPort>` (and
     `[::1]` where it can) for one `GET /callback?…`, and opens `browserUrl` in a browser tab over the app that can
     use the user's existing Claude login: a Custom Tab on Android, `ASWebAuthenticationSession` with callback scheme
     `mindwheel` and a shared (not ephemeral) browser session on iOS. Never a WebView: Google's sign-in refuses those.
     After signing in the page sends the tab to `http://localhost:<callbackPort>/callback?code=…&state=…`, which is
     the phone itself. Take it only on that path, with the `state` from `browserUrl` and a `code` (or an `error`);
     answer `302` with `Location: mindwheel://signin` (the tab closes and the app comes back), stop listening, and
     send everything after `?` as `claude.signIn.callback {query}`. The Mac checks the `state` (a wrong one would end
     Claude Code's sign-in, so it never goes on), hands the answer to `claude auth login`'s listener, and answers once
     it said how it went: `done` or `failed`, as for a code in step 3. Stop listening after 10 minutes, on Cancel, and
     when the sign-in stops running. When the port can't be taken, or there is no `browserUrl` (an older Mac, a
     Windows engine), do step 3 instead; it also stays as "Use a code instead".
  3. **The code** (always works): open `url` in the phone's browser (outside the app, where the user may already be
     signed in to Claude). After signing in, the page shows a code to copy. Show a field "Paste the code from the
     sign-in page" with Sign In, and Open the Page Again. `claude.signIn.code` with `code` as pasted (spaces and line
     breaks are dropped; the page's own address with `code=` works too): `phase` goes `finishing`, then `done` with
     `account`, `needed: false`, and the sessions carry on (their failed message goes again). Or `failed` with
     `message` in Claude Code's words ("That code wasn't accepted. It may be incomplete, expired, already used, or
     from an earlier sign-in attempt."): offer Try Again, which starts over with `claude.signIn.start` (a code only
     works once, for the sign-in that showed it).
  4. `claude.signIn.cancel` stops a sign-in that runs (`phase` back to `idle`). `claude.signIn.dismiss` puts `done` or
     `failed` back to `idle` once shown. `claude.signIn.check` asks Claude Code whether it is signed in now
     (`signedIn` with `account`, or `signedOut`): for when the user signed in another way, such as in a terminal on
     the Mac; signed in while `needed`, the sessions carry on as after step 3. The Mac also notices by itself when a
     session's turn goes through again.
- One sign-in runs at a time for the whole Mac: a second `claude.signIn.start` while one runs answers its state.
  `startedFrom` (`phone`, or `Mac`/`PC`) says where the running one was started. On the Mac, Sign In opens
  `browserUrl` in the Mac's browser, where signing in finishes it with nothing to paste; that also ends the one the
  phone shows, and the phone's one button finishes one started on the Mac.

| Method | Params | Result |
|---|---|---|
| `claude.signIn.get` | | `needed`, `phase` (`idle`, `checking`, `signedIn`, `signedOut`, `starting`, `waitingForCode`, `finishing`, `done`, `failed`), `machine` ("Mac"), `sessions[]{id, title, factory?}`, and when known `headline`, `reason`, `since` (seconds since 1970), `url` (while it runs), `account` (`signedIn`/`done`), `message` (`failed`), `startedFrom` (while it runs), `browserUrl` and `callbackPort` (while it runs, when known), `expiresAt` (when the login Claude Code has runs out, seconds since 1970) |
| `claude.signIn.start` | `browser?` (open the sign-in page in the Mac's browser as well; default false from phones, true from a desktop shell) | as `claude.signIn.get` |
| `claude.signIn.code` | `code` | as `claude.signIn.get`; `bad_params` when the paste holds no code, `failed` when no sign-in waits for one |
| `claude.signIn.callback` | `query` (what followed `/callback?`) | as `claude.signIn.get`, once `claude auth login` said how it went; `bad_params` when it isn't this sign-in's answer (another `state`, no `code`), `failed` when no sign-in with a `browserUrl` runs or its listener couldn't be reached (the phase goes back to `waitingForCode`, and the code still works), `unauthorized` from other people's MindWheels |
| `claude.signIn.cancel` / `claude.signIn.dismiss` / `claude.signIn.check` | | as `claude.signIn.get` |

## Pairing over Tailscale without a QR code

Bonjour doesn't cross Tailscale. While the Mac shows a pairing code, it sends every phone online on its tailnet
(`tailscale status`, OS android or iOS) one JSON line on TCP port 7879, every few seconds:
`{"v":1,"kind":"mindwheel.pair","name","owner","title","hosts":[…],"port","fp","expiresIn"}`. It carries no code. A phone with
MindWheel open listens on 7879, takes lines only from Tailscale addresses (100.64.0.0/10, fd7a:115c:a1e0::/48), lists
the Mac on its pairing screen until `expiresIn` runs out, and answers one line: `{"ok":true,"device":"<phone name>"}`.
The user taps the Mac and types the code; `pair` then works as with a scanned invite.

## Other people's MindWheels

Besides the owner's own phones, other people's MindWheels (a Mac, a phone) can connect to see and use the factories
the owner shares with them. No outside account is involved: each person's MindWheel makes a **key pair** once
(P-256, kept in the device's own key store where it has one) and goes by a name and an email the person sets. A
MindWheel trusts a key because its owner **allowed** it, it came with an **invite**, or it is on a **team list** in
one of the owner's project repositories. Turn it on in **Settings → Network** (the owner's MindWheel also needs
remote access on).

### Finding a MindWheel

- **Nearby:** a MindWheel that takes others announces itself with Bonjour as `_mindwheel._tcp` (the machine's name),
  with TXT `v=1`, `fp` (the certificate fingerprint to pin), `owner` (the owner's name), `title` (what the owner
  named it; see [The MindWheel's name](#the-mindwheels-name)), `key` (the first 16 hex of the owner's key id) and `joining` (`ask`,
  `teamOrAsk`, `teamOnly`, `anyone`). List them as "Nearby MindWheels", by `title` with the owner's name. Connect to the service's address and port as usual; pin `fp`.
- **Invite link:** `mindwheel://join?v=1&hosts=…&port=7878&fp=<sha256 hex>&invite=<code>&name=<machine>&owner=<name>&title=<its name>`,
  sent any way the owner likes. Hosts are tried as in the pairing invite, so it also works over Tailscale.

### Joining

A guest never pairs and never gets a token. On every connection:

1. `join.challenge` → `nonce`, `name` (the machine), `title` (its name), `owner{name, email, words}`, `joining` (false: it takes nobody).
2. `join` with `person{name, email, key}` (`key`: the public key as SubjectPublicKeyInfo DER, base64), `device`
   (the device's name), `platform` (`mac`, `android`, `ios`, `windows`), `invite?` (the code from a link) and
   `signature`: the DER ECDSA (SHA-256) signature, base64, of the UTF-8 text
   `mindwheel-join-v1\n<nonce>\n<fingerprint>`, where `fingerprint` is the certificate the guest **saw**, lower case.
   A signature for another certificate fails with `unauthorized`.

The answer's `status`:

- `admitted`: in. With `name`, `title`, `version`, `owner{name, email, words}` and `you{owner, name, email, via (approved/
  invite/team/open), words, role}`. `you.role` is what they are on this MindWheel: `admin`, `member` or `viewer`
  (`owner` for the owner's own; see [Members and roles](#members-and-roles); missing on Macs before 2026-12-23: a
  member). `you.owner` is true when the owner marked this key as their own (their other
  computer): it may then call every method, as a paired phone does.
- `pending`: the owner decides; keep the connection open. Show `message`, which holds `words`: four words from the
  guest's key that the owner sees too, to compare. The owner's answer comes as the event `join.decided` (`status`
  `admitted` with the same fields, or `denied` with `message`, after which the connection closes).
- `denied`: show `message` (blocked, this MindWheel takes nobody, or only its teams).

**Show who runs what.** Everything from a guest connection runs on someone else's computer: say so on every screen
("Runs on Anna's MacBook · you're an Operator"). `hello` on the owner's own phones has `owner{name, email, words}`
and `you{owner: true}`.

### What a guest may do

Per factory, the owner sets a **visibility**: `private` (only the people its rules name) or `network` (listed for
everyone who may connect, with the owner's defaults on top), and **rules**: who (`person` by key id, `email`, `team`
of a project, `trusted`: everyone allowed, invited or on a team list, or `everyone`) and **permissions**:

| Permission | Lets them |
|---|---|
| `see` | See it in the list |
| `view` | Its board, status and settings, and its sessions' transcripts |
| `answer` | Answer its questions; reply to its sessions |
| `control` | Start, pause, resume and stop it; put items back or skip them |
| `edit` | Change the settings the owner allows (`editable`) |
| `couple` | Couple it with a factory of their own (see [Coupling factories](#coupling-factories)) |

Roles are presets: `listed` (see), `viewer` (+view), `operator` (+answer, control), `editor` (+edit), `partner`
(+couple). An email only counts for someone the owner trusts. With nothing set for a factory, it is private.

A guest may call only these; anything else fails with **`forbidden`** (and a factory they can't see looks like
`not_found`):

| Method | Needs | Result |
|---|---|---|
| `hello` / `state` | | as the `admitted` answer |
| `factories.shared` | | `factories[]`: `id, name, status, running, owner{}, can[]` (their permissions, within their role), `scopes[]` (`id, title`: the scopes it works in), `adding` (`direct`, `approval` or `never`: how they may add tasks to it; missing on older Macs: `never` unless they may `control`), `requestsPending` (their requests on it that wait, and for admins everyone's), plus what `factories.status` gives when they may `view` |
| `factory.config.get` | `view` | as for the owner, plus `can[]`, `editable[]` (the rule keys they may change) and `owner{}`; `options.scopes` only the factory's own |
| `factory.config.save` | `edit` | `id`, `rules{}` with only `editable` keys (others: `forbidden`); the name can't change |
| `action.run` | per action | `factories.status` (see; only theirs), `factory.board`, `factory.get` (view), `factory.answer`, `factory.question.skip` (answer), `factory.start`/`pause`/`resume`/`stop`/`item.requeue`/`item.skip`/`queue` (control), `factory.update`, `factory.settings` (edit, editable keys only). `params.factory` must be the factory's id. `factory.queue` (not `remove`) also follows `adding`: `never` is `forbidden`; `approval` answers `done` with `data{pending: true, request{}}` and a `speech` saying it was sent for approval, and queues nothing yet |
| `work.create` | `adding` not `never` | as for the owner, with `factory` required (one they may see) and `scope?` only one of the factory's (default its first); `start` only counts with `control`. `direct`: made and queued at once, `status: "added"`. `approval`: nothing made yet, `status: "pending"`, `request{}`, `created: []` and `text` saying it was sent for approval. See [Task requests](#task-requests) |
| `factory.requests` | | `requests[]` (their own, and for admins those on factories they see), `pending` |
| `factory.request.withdraw` | | `id` of their own pending request. `request{}` |
| `factory.request.decide` | admin | `id`, `decision` (`approve`/`decline`), `note?`; never their own (`forbidden`). `request{}` |
| `action.confirm` / `action.cancel` | | only tokens this connection got |
| `session.get` | `view` | a session one of their factories works in |
| `session.send` | `answer` | `id`, `text` |
| `factory.couple` | `couple` | `factory` (theirs), `partnerFactory` (the guest's own factory id), `partnerName`, `items[]` (work items the guest's factory works on now). Send it again at least every 15 minutes while coupled: the owner's factory leaves those items alone until a claim is that old. `coupled: true` |
| `factory.uncouple` | `couple` | `factory`, `partnerFactory`. `coupled: false` |

Events a guest gets: `factory.changed` (factories they can see), `factories.changed` (what they may see or do
changed: ask `factories.shared` again), `factory.requests.changed` (one of the requests they may see changed) and
`join.decided`. Never the owner's other events, and no pushes.
The owner's own MindWheel on another computer (marked "It's me") may call every method a phone may, and gets the
events phones get for every platform (Macs from 2026-12-03 on; earlier ones send it none, so it asks again now and then).
What a guest does to a factory goes into its history with their name and device.

### Members and roles

Everyone the owner let in is a member of this MindWheel with one **role**, which the owner sets (new members are
`member`); see `docs/teams.md` in the MindWheel repository for the design:

| Role | Lets them |
|---|---|
| `admin` | Approve and decline others' task requests on the factories they see; on those factories also `answer` and `control` |
| `member` | What each factory's sharing gives |
| `viewer` | Only `see` and `view`, whatever a factory's sharing gives; adding tasks only where a factory names them |

A role never shows a factory its sharing doesn't. Each MindWheel keeps its own: the same person can be an admin on
one and a viewer on another, so show the role per MindWheel ("Runs on Build server · you're a Member").

### Task requests

Each factory says how each role adds tasks to it (`sharing.adding`): `direct`, `approval` or `never`, by default
admins `direct`, members `approval`, viewers `never`, with exceptions per person; the owner always adds directly.
Adding is `work.create` with `factory` and `factory.queue`. With `approval` the tasks wait as a **request**:

`request{}`: `id, factory, factoryName, by{id (key id), name, email, device, role, words}, titles[]` (new tasks),
`items[]` (work items to queue), `kind, description?, scope, start, at, status` (`pending`, `approved`,
`declined`, `withdrawn`, `failed`: approved but the tasks couldn't be made, see `problem`), `headline` (the line to
show: "Anna wants to add 2 tasks to API"), `decidedBy?, decidedAt?, note?` (the approver's), `created[]` (the work
items made or queued), `problem?`, `mine` (theirs), `canDecide` (this connection may approve or decline it now).

- **Approvers** (the owner's phones and shells, admins who see the factory) show pending ones in Needs you: the
  headline, the titles or items, who and from where, Approve and Decline with an optional note.
- **The requester** shows "Waiting for approval" where they added it, the factory's `requestsPending`, and their
  requests with status and note; they may withdraw a pending one.
- Approving makes the work items (as `work.create` does for the owner) and queues them; the factory's history
  says who asked and who decided. `factory.requests.changed` `{id, factory, status, pending}` goes to the owner's
  phones and shells and to the guests who may see the request; the owner's phones also get a push
  (`route: "factories"`, `id`: the factory). Ask `factory.requests` again.

### Coupling factories

Two factories on the same project, on different people's MindWheels, can work side by side. The guest couples one
of their own factories with a factory where they have `couple`, and sets, on their side:

- **Their tags:** items with these tags are the partner's; the guest's factory never takes them.
- **My tags** (optional): the guest's factory only takes items with one of these.
- **Waits:** "items tagged `ui` wait for `api`": such an item isn't started while an open item tagged `api` is
  left in the tracker.

Once a minute the guest's MindWheel reads the partner's board (`factory.board`) and leaves alone what it works on,
waits for or has in review, and sends `factory.couple` with what its own factory works on, so the owner's factory
leaves those alone too. A Mac shows both: "Works beside Anna's “API”" and "#12 waits for #8".

### The guest's MindWheel (Mac)

Build → Other MindWheels lists MindWheels found nearby and those joined before, each with its owner and whether it
is connected; under each, the factories it shares with you and your role. A shared factory shows "Runs on <machine>
· <owner>'s · you're an Operator", its board and questions, and only the buttons the owner allows (Start, Pause,
Stop, Settings… with only the editable settings). `mindwheel://join` links open there. It reconnects by itself, and
asks again only if the owner removed it.

### The owner's side

The owner's paired phones (never guests) manage it:

| Method | Params | Result |
|---|---|---|
| `network.get` | | `owner{}`, `settings{joining, advertise, defaults[] (rules), editable[]}`, `joiningChoices[]{id, title}`, `memberRoles[]{id, title, summary}`, `pendingRequests` (task requests waiting, all factories), `people[]{id, name, email, status (approved/owner/blocked), via, role (admin/member/viewer), devices[], words, teams[], connected[], lastSeen}`, `requests[]{id, name, email, device, words, at, waiting, teams[]}`, `invites[]{code, note, expires, usesLeft, link}`, `teams[]{project, title, members, you}` |
| `network.save` | any of `joining`, `advertise`, `defaults[]`, `editable[]`, `name`, `email` (the owner's own) | as `network.get` |
| `network.nearby` | `refresh?` (ask the tailnet again now) | `mindwheels[]{id, name, owner, title (null from MindWheels before names), hosts[], port, fingerprint, takesOthers (bool or null), via (nearby/tailscale)}`: other MindWheels this Mac can reach. Bonjour doesn't cross Tailscale, so the Mac also asks each computer online on its tailnet (`tailscale status`) on port 7878: the certificate it shows and its `join.challenge`, without joining. Kept for 30 s; announced ones without an address are left out. Also `computers[]{name, hosts[]}`: the tailnet's computers, which the phone keeps and asks itself when no Mac is connected |
| `network.decide` | `request`, `decision` (`allow`, `owner`, `deny`, `block`) | `done` |
| `network.person` | `id`, any of `status` and `role` (`admin`, `member`, `viewer`), or `forget: true` | `done`. Blocking or forgetting someone declines their pending task requests |
| `network.suggest` | `query`, `limit?` | `people[]{name, email, source (joined/team/ado/…), who}`: people to name in a rule while typing; `who` is the rule audience to use |
| `network.invite` | `note?`, `factories?{<id>: role}`, `days?` (7), `uses?` (1) | `code`, `link`, `expires` |
| `network.invite.revoke` | `code` | `done` |
| `factory.sharing.get` | `id` | `sharing{visibility, rules[]{id, who{kind, value?}, permissions[]}, editable?, adding{roles{admin, member, viewer}, people{<key id>: way}}}` (ways: `direct`, `approval`, `never`), `people[]`, `connected[]{id, name, device}`, `editableChoices[]{key, title}`, `roles[]{id, title, summary, permissions[]}`, `addingChoices[]{id, title}`, `memberRoles[]{id, title, summary}`, `pendingRequests` |
| `factory.sharing.save` | `id`, `sharing{}` | as `factory.sharing.get`. Without `sharing.adding` (older phones) the factory keeps its own |
| `factory.requests` | `factory?`, `status?` (`pending`: only those), `limit?` (50) | `requests[]` (pending first, newest first; see [Task requests](#task-requests)), `pending`. Macs with the `approvals` feature |
| `factory.request.decide` | `id`, `decision` (`approve`/`decline`), `note?` | `request{}`; `not_found` when gone, `bad_params` when already decided |

`network.changed` tells the owner's phones that people, requests or connections changed; a push says when someone
asks to join while the phone isn't connected (`route: "network"`).

**Team lists** are `knowledgebase/mindwheel-team.json` in a project's repository:
`{"members": [{"name", "email", "key"}]}`. Whoever can push to the repository can add themselves (MindWheel's Settings
→ Network → Team lists → Add Me), so the repository's own access decides who the team is. Never put anything else
in it.

## Messages

JSON text frames, one message each:

| Kind | Shape |
|---|---|
| Request (phone → Mac) | `{"id": "<unique>", "method": "<name>", "params": {...}}` |
| Answer | `{"id": "<same>", "result": {...}}` |
| Failure | `{"id": "<same>", "error": {"code": "...", "message": "<for the user>"}}` |
| Event (Mac → phone) | `{"event": "<name>", "data": {...}}` |

Error codes: `unauthorized`, `bad_code`, `bad_params`, `not_found`, `forbidden` (someone else's MindWheel asked for
something its owner doesn't share; show the message), `unknown_method` (the Mac's MindWheel is older than
the phone's), `unavailable` (the machine can't do it: a feature its platform doesn't have yet, such as meetings on a
Windows PC; show the message), `failed`.

A session the Mac no longer has (deleted: an incognito one archived, a conversation not kept, an archived one cleared
out after its days) answers `not_found` "No such session" to `session.get`, `session.send`, `session.stop`,
`session.abandon`, `session.archive`, `session.dismissQuestion`, `session.archiveAnswer` and `session.cancelMessage`
(the last four answered `bad_params` before Mac 2026-12-23); its actions fail with "No such session.". An archived
session is still found. Show such a session as gone, calmly and once (its screen says so, with a way back), drop it
from lists and back stacks, and stop asking about it: never an error with Retry.

Binary frames carry audio, screenshots and files: a 4-byte big-endian header length, a JSON header, then the
payload. Headers:

| Kind | Header | Payload |
|---|---|---|
| Meeting screenshot (phone → Mac) | `{"kind": "screen", "meeting": "<id>", "format": "jpeg", "seq": n}` | JPEG |
| Voice audio in (phone → Mac, API engine) | `{"kind": "voice", "conversation": "<id>", "format": "pcm16k", "seq": n}` | 16 kHz mono 16-bit little-endian PCM, ~40 ms per frame. `format` may also be `pcm24k` (24 kHz, what the Windows shell sends); the engine resamples by the header, and a frame without `format` is `pcm16k` |
| Voice audio out (Mac → phone, API engine) | `{"kind": "voice", "conversation": "<id>", "format": "pcm24k", "seq": n}` | 24 kHz mono 16-bit little-endian PCM |
| Meeting audio (desktop shell → engine) | `{"kind": "audio", "source": "system"/"microphone", "format": "pcm16k", "seq": n}` | 16 kHz mono 16-bit PCM of the computer's sound, for meeting transcription where the machine's own recognition can't listen to it (Windows); see engine-host.md |
| File chunk (Mac → phone) | `{"kind": "file", "delivery": "<id>", "seq": n, "last": true/false}` (`seq` starts at 0) | up to 256 KB of the file |

## Methods

| Method | Params | Result |
|---|---|---|
| `hello` | `token` | `name` (the computer's name), `title` (what this MindWheel is called; see [The MindWheel's name](#the-mindwheels-name)), `version` (the protocol's version, 1; not MindWheel's), `appVersion` (MindWheel's own version, such as `0.3.0`; null for a development build without one, and on Macs before 2026-12-18), `brain` (the AI's name: Claude, Codex…), `scope` (the Mac's current scope), `scopes[]` (`id, title, project, projectTitle, wide`, and `shows[]` or `all: true`: what it shows, see [Only the selected scope](#only-the-selected-scope); in the Mac's order, grouped by project), `sections[]`, `instance{id, name}` (the MindWheel instance open on the Mac; see [Instances](#instances)), `launcher` (`{port}` or null; see [Starting MindWheel from the phone](#starting-mindwheel-from-the-phone)), `features[]` (what this Mac can do that older ones couldn't: `liveVoiceTranscript` — live voice writes what is said into the session; `queue` — messages sent while a session works wait and go together; `senders` — items say who sent them; `testStop` — `test.stop` and `test.repair`; `restart` — `app.restart`; `dismissQuestion` — `session.dismissQuestion`; `archiveAsk` — `asksArchive` and `session.archiveAnswer`; `cancelMessage` — `canTakeBack` and `session.cancelMessage`; `quickWork` — `work.create`, `factory.queue` and `queued` on Up next cards; `factoryReview` — `waits.kind: review` and `factory.review`; `asking` — `asking` on sessions; `progress` — `progress` on sessions; `retry` — `connectionLost` and `canRetry` on sessions; `ping` — `ping` answered at once, coalesced change events; `listPages` — `sessions.list` `limit`, `before`, `since` and `version`; `stats` — `stats.summary`; `claudeSignIn` — `claude.signIn.*`, `needsSignIn` on sessions and `claudeSignIn` here (see [Signing Claude in again](#signing-claude-in-again)); `approvals` — roles, `factory.requests` and `factory.request.decide` (see [Task requests](#task-requests)); `update` — `app.update.check`, `app.update.install` and `app.update.progress` (only where this MindWheel can update itself); missing on Macs before 2026-12-03), `owner{name, email, words}` and `you{owner: true}` (see [Other people's MindWheels](#other-peoples-mindwheels)), `busy?` (true: MindWheel was too busy to answer within 2 seconds, so this is what it last answered; see [Connection](#connection). Macs with the `waiting` feature: `requests.waiting`, `busy` here, `state` `fresh` and `work.create` `progress`) |
| `state` | `fresh?` (true: wait for MindWheel itself, never an answer from the network layer while it is busy) | same as `hello` |
| `ping` | | `pong: true`, `at` (seconds since 1970). Answered at once, even before `hello` and while the Mac is busy: a liveness check (Mac 2026-12-18 and later) |
| `entries.list` | `scope`, `section`, `query?`, `tags?[]`, `limit?` | `entries[]`: `id, section, scope, title, date, summary, tags[], fields{status, kind, owner, due, waiting_on, start, end, work_item, raised_in, proposed_by, reason}` |
| `entries.search` | `query`, `scope?` | `entries[]` |
| `entry.get` | `id` | `id`, `frontmatter{}` (strings or string lists), `body` (Markdown), `extra{linked[]}` for facts |
| `entry.save` | `id`, `frontmatter{}` (only keys to change; `null` or `""` removes), `body?` | `saved` |
| `entry.new` | `scope`, `section`, `title`, `summary?`, `tags?[]`, `fields?{}`, `body?` | `id` |
| `inbox.approve` / `inbox.reject` | `ids[]`; `inbox.approve` also `note` | `done` |
| `facts.proposed` | `scope` | `entries[]` |
| `facts.pending` | `scope?` (only the facts that scope lists; Mac 2026-12-23 and later) | `entries[]{id, title, scope, kind (new/change), text, reason?, question?, updates? (the fact a change is for), updatesTitle?, proposedBy?}`: every fact waiting for the user's yes, in every scope (or in `scope`), newest first; a place of its own beside "Need you". Mac 2026-12-09 and later; older Macs answer `unknown_method` (use `facts.proposed` per scope) |
| `facts.decide` | `id`, `decision` (`approve`/`decline`) | `done`, `message`: a new fact is added or dropped; a change is made to the fact, or the fact is kept as it was |
| `work.create` | `scope?` (default: the Mac's current scope), `title` or `titles[]` or `text` (one task per non-empty line; `- `, `* `, `• `, `1. ` dropped), `kind?` (`pbi`, the default, or `bug`), `description?` (used when there is one task), `factory?` (a factory id: queue them there), `start?` (with `factory`: start or resume it when it isn't taking work), `sprint?` (current/next/none; default `current` with `factory`, else `none`), `progress?` (a token of the phone's own: the Mac sends `work.progress` events with it while it works; Macs with the `waiting` feature) | `created[]{id?, title}`, `failed[]{title, error}`, `queuedIn?` (the factory's name), `started`, `text` (what happened, to show as is). Quick tasks without a session: each becomes a work item in the project's tracker, assigned to the user. Queued ones go first in the factory's Up next, whatever its rules pick. Only on Macs with the `quickWork` feature (2026-12-13 and later). **With `accept: true`** (Macs with the `intake` feature) it answers at once, even while MindWheel is busy, and makes the tasks in the background: `accepted: true, request, count, text`. Send `request` too, an id of the phone's own (letters, digits, `-`, `_`; at most 64): the same one again is the same tasks, so a phone that lost the connection before the answer sends them again safely. At most 100 tasks. They show in `factory.board` `preparing` until made, each goes in Up next as soon as it is (once MindWheel has read the tracker), and `work.finished` says what came of them: it can arrive before this answer, so don't let `text` replace it |
| `work.status` | `request` or `requests[]` | `requests[]`: what `work.finished` has, for those the Mac knows (kept a day, failed ones a week). Macs with the `intake` feature |
| `work.retry` | `request` | Tries the failed tasks of a hand-over again: `retrying` |
| `work.dismiss` | `request` | Takes a finished hand-over's failed tasks off the board: `dismissed`, false while some of its tasks are still being made (offer Dismiss once none of its `items` are left) |
| `tracker.items` | `scope`, `mine?` | `me`, `items[]` (as the app's backlog: id, type, title, state, stage, sprint, assignee, tags…) |
| `sessions.list` | `scope?`, `archived?` (true includes archived ones), `limit?` (with `archived`: at most this many archived ones, newest first; the others are always all there), `before?` (with `archived`: only archived ones last changed before this, in seconds since 1970: the next page, from the oldest `updated` of the last), `since?` (a `version` from an earlier answer) | `version` (changes whenever anything in the answer would; Mac 2026-12-18 and later), `unchanged?` (true when `since` is the current `version`: `sessions` is left out, keep what you have), `moreArchived?` (true: `limit` left archived ones out; ask for the next page with `before`), `sessions[]`: `id, title, space (plan/build), role (solo/lead/member/overseer, or assistant for the assistant session), scope, state, busy, updated, count, needsYou, archived, lead? (a member's lead session id: show it under that lead), kind?, kindTitle?, origin?, link?, waitsFor?, factory?{id, name, workItem}, aboutFactory?{id, name}, asks?{question, options[]}` (asks: a question it put to the overview session, answered with `session.send`; aboutFactory: a session the user started about a software factory, `session.new` `factory`: list it under that factory in Build's Software factories section, not with its scope's sessions), `question?{text, options[], multi?, ask?, previews?{id, titles[]}}` (while it needs the user: the reply it waits on, its choices and things to look at, so a Needs you card needs no `session.get`; Mac 2026-12-17 and later. Show `options` as buttons and a field for an answer in the user's own words; `multi`: several may be picked. A reply that asks the user to pick from a plain list instead of a choices block ("Which should I take?" and a numbered list) is a question too, with the list as `options` and `ask` the question in a line (Mac 2026-12-18 and later). A question it put to the overview session comes here as well, with its options; so does an ask about the board, with `trackerAsk: true` and its options (show the `trackerAsk` card instead when you know it; see [Work items on the board](#work-items-on-the-board)), `denials?[]` (while it needs the user because it was refused tools: what was refused, so the card can offer Allow; as `session.get` `denials`. Mac 2026-12-18 and later), `waitsForReply?` (its last reply ends with a question but no options, and nothing else waits: the question in a line. Show it as "Waiting for your reply", quietly, not as Needs you; MindWheel asks the session once to put it as options, and when it does it becomes `question`. Mac 2026-12-18 and later. From then `needsYou` is true only when there is something to answer: a `question` with its options, `denials`, a `trackerAsk`, a `trustAsk`, or a prompt in Claude Code (`background.prompt`); the factory board's `waits` and the overview's waiting sessions name the same item, and answering it anywhere clears it everywhere), `limitStopped?` (true: a usage limit stopped it; it carries on by itself), `resumesAt?` (Unix seconds, while the limit holds), `landing?` (Build sessions whose code was looked up: where it is, as on [factory board](#factory-board) cards: `{state, title, detail, main, inMain, branch?, pr?, …}`), `prURL?` (the session's pull request on the web: its own, or the one it reviews; offer "Open Pull Request in Browser" in the session's menu. Mac 2026-12-17 and later), `prOutcome?` (Build: its pull request merged or closed; see [Merged and closed pull requests](#merged-and-closed-pull-requests)), `keeping?` (undecided/saved/incognito; see `session.keeping`), `trackerAsk?` (it asks whether to move its work item on the board; see [Work items on the board](#work-items-on-the-board). Counts as Needs you; Mac 2026-12-17 and later), `foreignFolder?` (it works in a repository that isn't a project in MindWheel: it edits or writes there, or runs git or a build there; only reading there doesn't count, and dependency, build, cache and temporary folders such as Xcode's DerivedData, `node_modules` or `~/Library` are never offered (Mac 2026-12-18 and later). Show a card "Add <folder name> as a project?" with one quiet line "In <parent, shortened as …/<last folder>> · this session works there, and it isn't a project yet", the whole path on hover or long press, an X in the corner (Not Now), and buttons wrapped and left-aligned: Add as a Project, Add to <selected scope> (when one is selected), Not Now, and a quiet Never for This Folder; answered with `session.folder`), `carry?` (together/takeOver: it carries on a session started outside MindWheel), `ask?` (see [Asking and incognito](#asking-and-incognito)), `queued?` (messages waiting for the turn running now), `offersArchive` (Build: its work is done and all it waits for is the user's word to archive it or keep it open, also when its question only offers that; mark the row "Can be archived" (teal), not "Needs you", and don't count it as waiting: `needsYou` is false for it from Mac 2026-12-16. Older Macs send `needsYou` true with it and wanted "Needs you". Missing on older Macs), `activity?` (while `busy`: what it does now in a few words, such as `Reading Login.kt` or `Helper “Android plan”: Searching for “isOnline”`; show it beside the working indicator. Mac 2026-12-12 and later), `asking?` (the index in its items of the reply whose question waits on the user; see below. Macs with the `asking` feature), `progress?` (where it is in its work: `{steps[], current (index into steps), now, next?, done}`, worked out by the Mac as the session goes. Show it as one quiet line at the top of the session, updated in place: a small dot per step with the current one wider, "Step 2 of 6 · <steps[current]>", and under it "Now: <now> · Next: <next>" (`Last:` instead of `Now:` while not `busy`); when `done`, "Done · N steps". A tap shows every step, done ones checked. Never post it into the conversation. Macs with the `progress` feature), `connectionLost?` (true: its turn failed because Claude couldn't be reached, such as a network or DNS error or the API down; `session.retry` carries it on where it was), `canRetry?` (true: its last error can be retried: show a Try Again button under the last error item that calls `session.retry`. Macs with the `retry` feature; see [Plan sessions](#plan-sessions), `needsSignIn?` (true: its turn failed because Claude isn't signed in: show the sign-in card under its last error instead of Try Again; it carries on by itself once signed in. Macs with the `claudeSignIn` feature) |
| `session.get` | `id`, `since?` (items already seen) | `session` (with `queued`: messages that wait for the turn running now; see [Session replies on the phone](#session-replies-on-the-phone)), `items[]` (`role`: user/assistant/error/status/tool/limit, `limit` being where a usage limit stopped it, once, with when it carries on; `text`, `at?`: ISO 8601 time it was sent or arrived, missing for items from before times were kept; `from?`, `body?` and `spoken?`: who sent it when it wasn't the user, see [Who a message is from](#who-a-message-is-from); `previews?{id, titles[]}`: an assistant reply with things to look at, see [Session replies on the phone](#session-replies-on-the-phone)), `count`, `denials[]` (what Claude was refused in its last turn, such as `Bash(npm run build)`; empty unless `session.state` is `blocked`), `fileGuess?` (an `ask` session: where it most likely belongs if kept, see `session.file`) |
| `session.cancelMessage` | `id` | `taken` (false when nothing could be taken back), `text`, `attachments` (how many went with it): takes back the user's last message while it waits for the turn to end or Claude hasn't started on it (the session's `canTakeBack: true`); if Claude had started, it stops. Put `text` back in the message box. Desktop: Esc does this, as Cancel and Edit. Only on Macs with the `cancelMessage` feature |
| `session.archiveAnswer` | `id`, `archive` (true: archive it; false: keep it open) | `answered` (false when it didn't ask), `archived`: the user's answer to a session with `asksArchive: true`. A session never archives itself on its own word: when it tries without the user saying so, it gets `asksArchive: true` and `state` `waiting`; show "Archive this session?" with Archive and Keep It Open. Only on Macs with the `archiveAsk` feature |
| `session.dismissQuestion` | `id` | `dismissed` (false when nothing waited): the user dismisses what the session asks, stuck or no longer worth an answer. It stops waiting (`questionLeftBehind` turns true, or `asks` goes and the overview session drops its copy); a later question waits again. Only on Macs with the `dismissQuestion` feature |
| `session.send` | `id`, `text`, `spoken?` (true: said out loud and the reply will be read aloud), `display?` (what the conversation shows instead of `text`; Mac 2026-12-11 and later, older Macs show `text`. Long pastes send none: they go in `text` as blocks, see [Long pastes](#long-pastes)) | `sent`. While the session has `asks` (a question it put to the overview session, which the overview may also answer), the text answers that question: the session and the overview are both told, and `asks` goes away (Mac 2026-12-08 and later; show `asks.question` with its `options` as buttons above the box, the session's `state` is `waiting`). While a usage limit is reached it fails with `limited`, whose `message` says until when: keep the text in the box and let the user send it later |
| `usage.get` | | How much of the plan's usage limits is used, as Claude Code reported it with its last turn: `brain`, `limited` (a limit is reached: nothing can be sent until it resets), `limit?{title, text, resetsAt?, resumeAt, since}` (`text` is a sentence to show as is; sessions it stopped carry on at `resumeAt`, Unix seconds), `checked?` (when it was reported), `windows[]{id (five_hour/seven_day/…), title (5-hour, Weekly…), percent?, resetsAt?, status (allowed/allowed_warning/rejected)}`. Show `limit.text` across every screen while `limited`, and lock every message box |
| `stats.summary` | `days?` (default 14, at most 90; today included), `scope?` (count only what that scope shows; see [Only the selected scope](#only-the-selected-scope); absent: everything) | What happened each day, for charts: `days[]{date, sessions, messages, questionsAnswered, factoryDone, prsMerged, buildsOk, buildsFailed}`, oldest first and today last, every day present (zeros too); `totals{sessions, messages, questionsAnswered, factoryDone, prsMerged, buildsOk, buildsFailed}` over those days; `generated` (Unix seconds). `date` is `YYYY-MM-DD` in the Mac's time zone. Counted from what the Mac keeps, so older days can show less than happened: `sessions` — sessions started that day that are still kept (deleted sessions and incognito ones gone at quit are not counted; archived ones are); `messages` — the user's own messages in them (typed, spoken, or written in the terminal of a shared session; not those from other sessions, the factory or the app; messages saved before times were kept have no day and aren't counted); `questionsAnswered` — the user's messages that answered a reply ending with choices to pick from, plus factory questions answered or left to the session on the board (answered for them, or closed by a merge, don't count; one answered in its session counts once); only the factories' current runs are kept; `factoryDone` — factory items that finished on that day and are in Done now (not those whose pull request still waits to be merged), in the factories' current runs; `prsMerged` — the user's own pull requests merged: by their closing time for the tracker's last 7 days, before that by when a session noticed its pull request merged; `buildsOk`/`buildsFailed` — test deliveries by when they started (`wentWrong` failed; ones still building aren't counted); the Mac keeps the last 40, and a build that replaces an earlier one drops it. The Mac counts at most once a minute per `days` and `scope` and answers from that in between, so it is cheap to ask whenever the tile shows. Only on Macs with the `stats` feature; an older one answers `unknown_method` |
| `session.new` | `space`, `title?`, `scope?`, `message?`, `spoken?` (as for `session.send`), `assistant?` (Plan only: an assistant session, as `assistant.open` makes), `ask?` (started from Ask MindWheel: listed under Questions, apart from the work sessions), `incognito?` (nothing of it is kept; see [Asking and incognito](#asking-and-incognito)), `factory?` (a factory id: a Build session about that factory, told what it is doing, in its scope unless `scope` is given; listed with `aboutFactory`. Mac 2026-12-08 and later) | `id` |
| `session.keeping` | `id`, `keeping` (`saved`/`incognito`) | `keeping`. Sessions are saved by their first message (Mac 2026-12-08 and later): show no Save or Abandon. `keeping: undecided` only means nothing is written in it yet; the Mac drops such a session when the user leaves it. Offer an Incognito switch when starting a session, before anything is written (`session.new` `incognito`), and show a quiet line on an incognito session. An incognito session is never written to disk, the AI is told to keep nothing from it, `session.get` gives it no `suggestions`, archiving it deletes it, and it is gone (its transcript too) when MindWheel closes. Sessions without `keeping` are saved |
| `session.capture` | `id`, `url`, `text`, `title?`, `browser?` (where it was opened, as Claude is told: "the MindWheel app's browser" from Windows; default "the MindWheel app on my phone") | `shared`, `words`. A page the user opened on the phone, where they are signed in, for a reply's `capture` block: the Mac saves its text and tells the session where it is, and the conversation shows "🌐 Shared “title” (N words)" (Mac 2026-12-11 and later). A reply ending with a fenced `capture` block (one URL per line) asks for this: show a button per URL that opens it in the app's own browser with a Share with MindWheel button, which sends the page's visible text here. On an older Mac (`unknown method`) say it can't take pages yet |
| `session.backgroundAnswer` | `id`, `option` | `answered`. Picks a choice in what a background session waits for (`background.prompt`, see [Background sessions](#background-sessions)); `gone` when it no longer waits for it (Mac 2026-12-11 and later) |
| `session.trust` | `id`, `trust` (bool) | `trusted`. Answers a session's `trustAsk {folders[], why}` (in `session.get`'s `session`): it asked to have folders trusted in Claude Code, which `claude --bg` needs. Show it as a card with the folders, `why`, and Trust / Not Now buttons; trusting writes Claude Code's own setting on the Mac and the session goes on (Mac 2026-12-11 and later) |
| `session.file` | `id`, `space` (`plan`/`build`) | `space`. Keeps a conversation started from Ask MindWheel (`ask: true`) as work: it leaves Questions and lists with the sessions of `space`, moving there when it was in the other one (Mac 2026-12-11 and later). See [Asking and incognito](#asking-and-incognito) |
| `session.abandon` | `id` | `abandoned`: the session is deleted with what Claude Code kept of it. Kept for older apps |
| `session.restore` | `id` | Brings an archived session back (Mac 2026-12-08 and later; older Macs: `session.archive` `archived: false`). Ask the user first ("Bring it back?"); Cancel does nothing. `{restored: true, session}` (as in `sessions.list`; missing for a linked conversation, which only leaves the archive): open it. When Claude Code no longer has its conversation, the session carries on from the messages the Mac kept. `{gone: true, message}`: nothing of it was left, so the Mac deleted it: drop it from the list and show `message`. The Mac also deletes archived sessions by itself after the days set in its Settings (a month unless changed) |
| `session.stop` | `id` | `stopped`: stops what the session is doing, without asking (Mac 2026-11-24 and later; before that, run the `session.stop` action, which asks first) |
| `session.archive` | `id`, `archived` (false takes it out of the archive) | `archived` |
| `session.prAnswer` | `id`, `answer` (`archive`, `cleanUp` or `keep`) | `answer`, `text` (what the Mac did, in a sentence or two), `archived`; see [Merged and closed pull requests](#merged-and-closed-pull-requests) (Mac 2026-12-04 and later) |
| `app.structure` | `scope?` | `scope`, `modes[]`; see [App structure](#app-structure) |
| `kb.run` | `args[]`, `stdin?` | `output`: runs the `kb` command; reaches whatever has no method yet |

### Plan sessions

The Mac's Plan → Sessions lists every Plan conversation the user can come back to, wherever it was started: in
Sessions, from a research, an idea, a discussion, a follow-up, a meeting, a goal, an entry, or the Ask window. Show
the same list on the phone from `sessions.list`.

Each item has:

- `kind`, `kindTitle` (Plan items, and Build items with `ask`; left out for other Build sessions): the section it goes in. In this order: `assistant`
  (Assistant), `workItems` (Work items: creating PBIs and bugs), `research` (Research), `ideas` (Ideas),
  `discussions` (Discussions), `followups` (Follow-ups), `meetings` (Meetings), `goals` (Goals), `entries` (On
  entries: any other KB entry), `questions` (Questions: everything else). Show a section only when it has items.
- `origin` (optional): what it was started from, an entry id (`acme/research/2026-11-20-auth`), or `goals/<name>` for
  a goal. Open it with `entry.get` (or the phone's own screen for it).
- `archived`: archived by the user. Archived items don't count anywhere and never "need you"; list them last, folded,
  as "Archived · n". A Plan session that gets a new message comes out of the archive by itself.
- `needsYou`: it waits for the user (a question, or a tool it was refused). Always show these, however old.
  `waitsFor` (optional) says why in a line ("Asks: Which database?"); show it under the title.
- `factory` (optional, Build): `{id, name, workItem}` when a software factory started it (or its lead). Say so on
  the row, so the user knows where a session that needs them comes from.
- `link` (optional): `{screen, id}` for a conversation that lives in its own place on the Mac rather than in a
  session: a meeting's chat (`screen: "meeting"`, `id`: the meeting entry), a goal's coach (`screen: "goals"`, `id`:
  the goal id) or one of the Ask window's conversations (`screen: "ask"`, `id`: the conversation; Macs before
  2026-12-03 had one per scope and gave the scope). Its `id` starts with `link:` and its `role` is
  `linked`; `session.get` and `session.send` don't take it. Tapping it opens the matching screen on the phone, or
  the Mac with `app.show` `screen`/`id`. It can be archived like a session.

Without `archived: true`, archived items are left out. With `scope`, the list is what the Mac shows for that scope:
sessions in the scope or in a scope it includes (the split layout's Overview includes every scope), sessions on an
entry the scope shows (an entry tagged with the scope counts, so a research in `acme` tagged `android` shows in
both), and sessions with no scope. Without `scope`, every session.

The Mac groups them like this: items updated in the last 14 days (and any that are running or need the user) go in
their `kind` section, newest first; the rest go in a folded "Older · n" section; archived ones in a folded
"Archived · n" section at the bottom. The Plan badge counts `needsYou` items that aren't archived.

Archive and unarchive with `session.archive` (`id`, `archived`), which also takes `link:` ids. The `session.archive`
action does the same for sessions.

### Background sessions

A project's own skill can start Claude Code background sessions (`claude --bg`) from a MindWheel session, as the twin
contract does for its platform sessions. MindWheel doesn't run them: it finds them in `claude agents` and lists them as
members under the session that started them (Mac 2026-12-11 and later), with their transcript and state; `blocked`
means one waits in Claude Code for a permission or an answer. Such a session carries `background {id, name, attach}`. It is `busy` (state `working`) while Claude Code runs its turn and also while a helper it started in the background still works after its turn has ended, with `activity` saying what it or the helper does.
Its lead talks to it, and the user can too: show the message box as for any session, with a line that Claude Code
runs it and its lead talks to it, and offer `session.stop`. `session.send` to it shows the message at once and delivers
it in Claude Code (typed into it while it runs, or waking it with `claude --bg --resume` once stopped); its transcript
doesn't add it twice. While it is `blocked`, `background.prompt {title, detail, options[], permission}` is what it
waits for (Mac 2026-12-12 and later also reads it from the session's transcripts): `permission: true` is a tool call
to allow, with the command or file in `detail` (show it in a monospaced box) and the options Allow and Don't allow;
otherwise a question with its choices. Show the title, the detail and a button per option, and answer with
`session.backgroundAnswer {id, option}` (the option's index); the Mac answers it in Claude Code and the state moves
on. A prompt with no options can only be answered on the Mac's terminal: say so. While it waits on a prompt with
options, `session.send` adds a line asking to answer it first. `blocked` without `prompt`: it finished its turn and
waits for a reply, so point at the message box.

### Long pastes

Text pasted into a message box with 8 lines or more, or 800 characters or more, doesn't fill the box: a token goes in
at the cursor, `[Pasted text #1 · 23 lines]` ("1 line" for one), numbered per message. Text can go before and after
it, a message can hold several, and deleting a token removes its paste. On send, each token is replaced in place by a
block on lines of its own (spaces beside the token go):

```
<pasted-text lines="23">
…the text as pasted, trailing new lines left off…
</pasted-text>
```

`</pasted-text>` inside the text is written `<\/pasted-text>`; undo that when showing it. No `display` is sent for it
(Mac 2026-12-18 and later; older Macs sent a `📋 Pasted text · N lines` placeholder as `display`).

Wherever a user message shows (live, loaded from the transcript, and the `session.send` echo), find the blocks and
show each in its place as a collapsed pill: the paste icon, "Pasted text · 23 lines" and the first line faded. A tap
opens the whole text in place: a quiet inset block in the bubble, ordinary text in the bubble's colour, wrapped and
never scrolling sideways, scrolling on its own beyond about 20 lines, with Collapse and Copy. Text around the blocks
shows as usual. An unclosed block is plain text. KBCore's `PastedText` holds these rules (`segments(of:)`,
`message(withTokens:pastes:)`); Android `remote/PastedText.kt`, iOS `MindWheelCore/PastedText.swift` and Windows
`MindWheel.Client/Structure/PastedText.cs` mirror it.

### Session replies on the phone

What `session.get` gives is the Mac's transcript as is:

- `tool` items are the steps Claude took, one line each: `<tool>\t<summary>[\t<command>]` (a `Bash` step has Claude's
  description, then the command). The Mac folds consecutive tool items into one collapsed "steps" row; a user or
  assistant message starts a new one.
- An assistant reply that asks the user ends with a fenced ` ```choices ` block (` ```choices multi ` for several
  answers), one option per line, the recommended one first and marked `(Recommended)`; a ` ```strategy ` block lists
  strategy slugs the same way. Show the options of the **last** reply as buttons while the session waits for the user
  (`state: waiting`, not `busy`); a tap sends the option's text, without `(Recommended)`, with `session.send` (several
  picks joined with `, `; a strategy as `Use the “<title>” strategy (<slug>).` or `No strategy.`). Older replies'
  options are plain text. On Macs with the `asking` feature, the session's `asking` names that reply instead: it
  can be an earlier one when Claude went on by itself after asking (a helper of its own reported back), and it stays
  answerable while Claude works then (`busy`); the answer goes when its turn ends. No `asking`: nothing to answer.
- An assistant item with `dismissed: true` is a question the user dismissed (`session.dismissQuestion`): show it
  smaller and greyed out with "You dismissed this question", so it doesn't take focus but stays on record.
  `session.dismissQuestion` on a session with `asksArchive` means Keep It Open.
- The Mac also settles questions on its own: a session's question once its work is done (its factory task finished,
  its work item or pull request is done), or once Claude judges that what its lead and members said since answers or
  replaces it. The session stops waiting (`needsYou` false, `questionLeftBehind` true) and its conversation gets a
  status item "This question no longer needs you: <why>." A factory's open question closes the same way, and when its
  task finishes or its session went on after hearing from the user (or, for a member, its lead): it leaves
  `questions`, the card loses `waits`, and the factory's events say why. Clients need nothing new for this.
- `session.questionLeftBehind: true`: the session's last reply asks something, but the user has since written in a
  session of the same work (its lead, a member, or the session the overview session asked about), so it doesn't
  wait for an answer: show its choices as history, not as buttons to answer, and don't count it as needing the user.
- A reply can hold a ` ```meters ` block (2026-12-15 and later): one bar per line, `Label | amount | detail?`, where
  the amount is a percentage (`42%`) or `part/whole` (`3/10`, `32.5k / 1m`; numbers may end in k, m or b) and the
  detail is optional. Draw each line as its label and amount over a bar, with the detail under it; a bar at 90% or
  more is drawn in a warning colour. A line without an amount is left out. Claude uses it for usage, progress and
  budgets, and the Mac turns a built-in command's output (`/usage`) into it. A client that doesn't know the block
  shows it as code.
- A reply that asks the user to choose between things to see has a ` ```previews ` block (`Title | /path` per line)
  before its choices: don't show the block as text. Its item in `session.get` carries `previews{id, titles[]}` (Mac
  2026-12-09 and later): show a "Review options" button that opens `preview.get` with `delivery` = `id` and `path`
  `index.html` in the preview web view, which also fetches the slides (relative paths) through `preview.get`. The
  page is a slideshow: previous/next, swipe, arrow keys, pinch and buttons to zoom. Since 2026-12-14 a question that
  only links to or names image or HTML files (Markdown links, bare paths) also carries `previews`, made from the
  files that exist; its text still shows the links, so show the button above the text. Show the button wherever
  the waiting question shows too (a session's Needs you card, Home's waiting list, a factory card's `waits`), not
  only in the transcript. A question about something to see with nothing to show makes the Mac ask the session
  once, out of sight, to render it and ask again with previews (a status item says so).
- `state: blocked` means Claude was refused a tool; `denials[]` says what. The `session.allow` action (`id`) allows it
  for that session; `session.allow_always` (`id`) also allows it for every session from now on (offer both: "Allow
  for This Session" and "Always Allow"; Mac 2026-12-17 and later). `tools.always_allowed` lists them (`tools[]`), and
  with `set` replaces the list, for a settings screen where they can be removed. Nothing is posted in the user's name: when a question is open it stays open (a status item
  says what was allowed, and Claude hears it with the answer); otherwise Claude retries on its own, shown as a
  message `from` the app. A refusal stays through the user's replies (answering a question doesn't clear it) until
  it is allowed, dismissed with `session.dismiss_denials` (`id`), or the same call runs in a later turn. Show both
  buttons: Allow and Dismiss.
- `spoken: true` on `session.send` and `session.new` (Mac 2026-11-24 and later; older Macs ignore it) asks Claude for
  a short spoken-style answer. The transcript shows the message as the user said it, with `spoken: true`.
- **Nothing runs in parallel in a session.** A message sent while it works (typed or said) shows in the transcript
  at once but waits; `session.queued` counts those. When the turn ends they go to Claude together, as one turn,
  asking it to answer each and to say which it is answering when there are several. Show "n waiting: it gets to
  them when it's done" above the input while `queued` > 0. (Macs before 2026-12-03 queue each as a turn of its own.)
- `session.changed` comes for every change of the transcript: a message sent or queued, a stop, a note from the
  app, as well as Claude's own output.

#### Who a message is from

Claude reads everything it is sent as a user turn, but not all of it is the user's: another session writes to it,
MindWheel tells it a limit has reset, a software factory gives it its next step, the voice assistant passes on what
the user said. Those items have `from{name, kind}`:

| `kind` | Who | `name`, for example |
|---|---|---|
| `session` | another session (a lead, a member, a reviewer) | Session “Login screen” (lead) |
| `overview` | the overview session | Overview |
| `app` | MindWheel itself: carry on after a limit, a build's result, an offer | MindWheel |
| `factory` | a software factory | The factory |
| `voice` | the voice assistant of live voice: what it handed to the session, and what it said out loud | Voice |
| `cli` | the `kb` command line | The command line |
| `person` | someone the user shares a factory with, answering one of its sessions | Ann |
| `outside` | the user, in the terminal or Claude desktop where a session carried on "together" was started (Mac 2026-12-17 and later) | Terminal, Claude desktop |

Draw these on the left, like Claude's replies, never on the right where the user's own messages go, in a look of
their own (another colour, an icon for the kind) with `name` above them. **Except `outside`**: those are the user's
own words, written elsewhere: draw them on the right as the user's bubble, with a small caption "From <name>" (a
terminal or window icon). They arrive with `session.changed` within a few seconds of being written there. `body` is the message without the sender
line that `text` starts with for older apps (`✉ <name>`); show `body`. An item without `from` is the user's (role
`user`) or Claude's (role `assistant`). `spoken: true` marks what was said out loud: the user's words in live voice,
and the voice assistant's (role `assistant`, `from.kind` `voice`).

#### Asking and incognito

Ask MindWheel (the phone's home card, the Mac's Ask window) starts a conversation that is kept
like any other, but isn't work: `session.new` with `ask: true` (and `assistant: true` in Plan). It lists with
`ask: true`: in Plan under its `kind` (Assistant or Questions); in Build with `kind: "questions"` and `kindTitle:
"Questions"`, in a Questions section after the scopes' sessions, never among them. It counts toward "needs you" as
usual.

When the user leaves such a conversation on the phone, ask whether to keep it, with three buttons: keep it in Plan,
keep it in Build (`session.file`), or don't keep it (`session.abandon`). Preselect the space in `session.get`'s
`fileGuess` (`plan`/`build`, given while the session is `ask`: Build when it was about code); dismissing the question
stays in the session. Incognito ones aren't asked about. A Mac without `fileGuess` can't file them: don't ask.

`incognito: true` on `session.new` (or `voice.start`'s `newSession`) starts it incognito, as `session.keeping`
`incognito` makes an open one: the Mac never writes it to disk, Claude keeps no transcript of it, and it isn't added
to prompt history. It lists with `keeping: "incognito"` while it exists; archiving it deletes it, and it is gone when
MindWheel quits. Offer it as a switch where a question is started, and mark incognito sessions with an icon in lists
and in the chat.

### Merged and closed pull requests

The Mac follows each Build session's pull request by itself (whether or not a window shows it). When it merges or
closes, the session's transcript gets a `status` item saying so ("Pull request #12 was merged into main."), once per
pull request, and the session's `sessions.list`/`session.get` item gets `prOutcome`:
`{number, url?, state (merged/closed), base, main, inMain, mine (the user's own pull request), text (the transcript's
line), at (Unix seconds), asks, cleanUp, question?, detail?, answer? (archive/cleanUp/keep)}`.

While `asks` is true, show an offer on the session screen, in the layout: `text`, then `question` and `detail`, and
the buttons Keep, Archive and, when `cleanUp` is true (the user's own pull request merged into main), Archive and
Clean Up. Send the choice with `session.prAnswer`; show its `text`. Keep leaves the session in the list and it
doesn't ask again; Clean Up archives it and removes its worktree and branches where nothing would be lost (what
would lose something stays, and `text` says what). Older Macs have no `prOutcome`.

### Work items on the board

The Mac moves a session's work item on its tracker's board as work starts on it (Implement, a factory's start), a
pull request is made or linked for it, and its last open pull request is merged. The user's rules say where it goes
(per project, work item type and tag); a rule never moves an item backwards, and with no rule (or a rule naming a
state the type doesn't have) the item's Build session asks. Azure DevOps and MindWheel's own tracker are moved by the
Mac; for Jira, GitHub and Linear the session is told to do it with its connector. Each move adds a `status` item to
the session ("Moved #4211 to Active in Azure DevOps (your rule for PBIs in Shop).").

An Azure DevOps board also has columns, separate from the state: each column keeps an item of a type in one state,
and several columns can share one (Active and In PR both In Progress). When the item's board is known (Mac
2026-12-18 and later), the Mac knows its column and the board's columns, and can move it to a column, which keeps the
state or changes it to the column's ("Moved #7311 to the In PR column in Azure DevOps, still In Progress."). As work
starts it offers the first column of the in-progress state; for a pull request, a column named like In PR, In Review,
Code Review, PR or Review, which keeps the state (else a review state, as before, else nothing); once merged, the
Resolved state when the type has one (never Done then: testers move it to Done), else Done or Closed. An item already
in that column or past it isn't asked about.

The ask is the session's `trackerAsk` (in `sessions.list` and `session.get`'s `session`):
`{workItem, title, type, event (start/pr/merged), current, suggested?, states[]{name, category}, tags[], scope,
scopeTitle, tracker, question, remember[]{title, tag?}, reason?, column?, columns[]{name, state}, suggestedColumn?,
options[]}`.
`type` is the tracker's name for it (Product Backlog Item, Bug, User Story…); `states` are the type's states in
workflow order with their categories (Proposed, InProgress, Resolved, Completed, Removed), empty when the tracker is
reached only through Claude; `reason` says why it asks although a rule matched. `column` is the item's board column
when asked; `columns` are its board's columns in order, each with the state it keeps this type in (empty without a
board, and on older Macs); `suggestedColumn`, when set, is what the primary action does (move the column), and
`suggested` stays the state suggestion, if any. It is not a chat message: show it as a card in the session, in the
layout (like the `foreignFolder` card), and in Needs you, laid out calmly and left-aligned:

- a header with a small board icon and "Move #<workItem> on the board?", and a close X at the top right ("Close
  without moving": `session.tracker` with `dismiss: true`);
- under it the item's `title` (one or two lines), a quiet line "<type> · <current> · column <column> · <tracker>",
  what happened (start: "Implementation started", pr: "A pull request was made", merged: "The pull request was
  merged"), and `reason` when there is one. (`question` says all of it in one sentence, for a screen reader or an
  older card.);
- buttons, wrapping whole: the primary "Move to <suggestedColumn>" (with "(stays <state>)" when that column's
  `state` is `current`) when `suggestedColumn` is there, else "Set to <suggested>" when `suggested` is there;
  "Another column or state…" listing `columns` (all but `column`) and `states` (all but `current` and Removed) in
  two sections (a text field when both are empty); "Leave It";
- under them a small "Remember:" row: "Just this once" (the default) or one of `remember[].title` ("Every time for
  PBIs in Shop", "Every time for PBIs tagged web in Shop"), as buttons.

Answer with `action.run` `session.tracker` (`id`, `column` or `state` or `leave: true`, `remember: once|always`, and
the chosen `remember[].tag` as `tag`); `dismiss: true` closes it without moving anything and without a rule, the same as
Leave It just this once. It is an action: show its `speech` when it fails. Macs from 2026-12-19 also answer it as a
method of the same name, with the action's outcome, for phones that called it that way.

The ask also comes as plain options (Mac 2026-12-18 and later), so a card that doesn't know `trackerAsk` still shows
buttons and never only a field: `trackerAsk.options`, a factory card's `waits.options`, and `sessions.list`
`question{text, options, trackerAsk: true}` (the ask's `question` as text) while nothing else is asked. They are
the primary ("Move to In PR (stays In Progress)" or "Set to Resolved") when there is one, else the type's next
states ("Set to Resolved", "Set to Done"; or the board's next columns, "Move to In PR", when the states aren't
known), and last "Leave it". Sent back as text they answer the ask just this once, as its buttons would: an option
moves to its column or state, "Leave it" leaves it, and a column or state named on its own ("In PR", "move it to
Resolved") moves there. While the session asks nothing else, a clear yes (yes, ja, ok, sure, move it, do it…)
takes the primary (or the only move offered) and a clear no (no, nej, leave it, don't…) leaves it. Such an answer
closes the ask and doesn't go on to Claude; anything else goes to the session as before. This holds for
`session.send` and for `factory.answer` with `factory` and `work_item` (or `session`) instead of `question`, which
fails with the options to pick from when the text doesn't answer the ask.

When the board's columns can't be read (Azure DevOps refuses the team's boards, no team's area holds the item, or no
board shows its type), `reason` says so ("Couldn't read its board's columns: …"); a refusal is kept for an hour,
then asked again. An item whose own column is named like a review column (In PR, Code Review…) isn't asked about
for a pull request even then. `always` saves a rule for the item's type in its project. The ask goes away by itself when the
item reaches `suggestedColumn` or `suggested` or goes past them on the board (the Mac reads the item again soon after
asking and on each refresh), and a later event replaces it. Factories don't wait for it.

`tracker.rules` lists the rules for a settings screen: `rules[]{id, event, scope (null: all projects), type (null:
any), tag (null: any), action (set/column/ask/leave), state? (with set), column? (with column), sentence, created}`
(`sentence` is Markdown, such as "When **work starts** on a **Bug** in **Shop** → **Move to Active**", or "When **a
pull request is made** for a **Bug** in **Android** → **Move to the In PR column** (stays In Progress)"),
`events[]{id, title}`, and `projects[]{scope, title, tracker, types[]{name, states[]{name, category}, columns?[]{name,
state}}}` (the types, states and board columns known so far; pass `scope` to fetch that project's first). `set` (an
object, or the same as JSON text) adds a rule, or changes the one with its `id` (fields left out keep their value);
`remove` (an id) deletes one. The most specific rule wins: a tag counts most, then the type, then the project; a tie
goes to the newest. A column rule moves forward by the board's column order and never to a state the item is past;
only as work starts may it go back to an earlier column of the same state. A column the board doesn't have asks
instead. Group the rules by project with All projects first, each row its `sentence`, and edit one with pickers for
event, project, type, tag (optional) and action (Move to <column or state> / Ask me / Leave it), the targets coming
from `types[].columns` and `types[].states` in two sections, Columns and States (free text when there are none).

### App structure

`app.structure` (`scope?`, the current scope when left out) gives the Mac's sidebar for each mode, in the user's
order, so the phone can show the same structure:

```json
{"scope": "acme", "modes": [
  {"id": "plan", "title": "Plan", "sections": [
    {"id": "today", "title": "Today", "icon": "sun.max", "count": 3},
    {"id": "sessions", "title": "Sessions", "icon": "bubble.left.and.text.bubble.right", "count": 2, "needsYou": 1},
    {"id": "research", "title": "Research", "icon": "binoculars", "group": "Planning", "count": 1}
  ]},
  {"id": "build", "title": "Build", "sections": [
    {"id": "overview", "title": "Overview", "icon": "binoculars.fill"},
    {"id": "scope:android", "title": "Android", "icon": "folder", "group": "Sessions", "count": 4, "needsYou": 1}
  ]}
]}
```

Each section: `id`, `title`, `icon` (an SF Symbol name; map it to the phone's own icons), `group?` (the sidebar
heading it sits under: `Planning`, `Work`, `Sessions`; none for the rows at the top), `count?` (what the Mac shows
as the row's badge: open items, or sessions), `needsYou?` (how many wait for the user; show it prominently).

Plan's sections, in order: `today`, `reminders` (counting the scope's reminders, see [Only the selected
scope](#only-the-selected-scope)), `goals` (across scopes), then for the scope `project`, `sessions`,
`overview` (only when the scope has one), the Planning rows in the user's order (`notes`, `inbox`, `decisions`,
`meetings`, `discussions`, `ideas`, `research`, `facts`, `followups`, `references` by default), then the Work rows in the user's
order (`backlog`, `pullRequests`, `architecture` by default). A section id that is a KB section (`research`,
`followups`…) lists with `entries.list` `section`; `sessions` with `sessions.list` `scope`; `pullRequests` with the
`prs.list` action; `today`, `reminders`, `goals` with the `today.plan`, `reminders.list` (with `scope`), `goals.list` actions;
`project` with `projects.list`.

Build's sections: `overview` (the overview session), `factories` (the software factories), `testing`, then one
`scope:<id>` per scope with recent Build sessions (grouped under `Sessions`; its sessions are the `sessions.list`
items with `space: "build"` and exactly that `scope`; `scope:` alone is the sessions with no scope), and `archived`
when some are archived. With `scope` (Macs 2026-12-23 and later) only the scopes it shows get a row, and the badges
(factories running, their questions, pull requests waiting, archived sessions) count only what it shows.

The order changes when the user drags rows on the Mac; fetch it again on `index.changed` and when the app comes to
the front.

### Projects and scopes

A project (such as Acme Go) has **locations**, the folders on the Mac its code lives in, each with a name, and
**scopes**: one project-wide scope that shows everything in the project, and one per app or part (Android, iOS…).
A scope works on some of the project's locations (`paths`), can also show other scopes of the project (`includes`),
and can read other scopes' knowledge without changing their code (`related`). The phone keeps its own current
scope per Mac; `project.select` (an action) also makes it the Mac's current one.

| Method | Params | Result |
|---|---|---|
| `projects.config.get` | | `current` (the Mac's current scope id, or null), `home` (the Mac's home folder), `projects[]`: `{id, title, locations[]{name, path, exists, repository}, scopes[]{id, title, wide, paths[], remotes[], includes[], related[], entries}}`. Paths start with `~` for the home folder |
| `projects.config.save` | `id?` (none or `""`: a new project), `project{title, newId?, locations[]{name, path}, scopes[]{id?, title, wide?, paths[], remotes?[], includes?[], related?[]}}`, `instance?` (a new project only: the id of the [instance](#instances) to add it to; left out, the open one) | `id` (the project's), `scopes[]` (its scope ids, in order), `instance` (the instance's id). Fails with `bad_params` and a message to show as is |
| `folders.list` | `path?` (default `~`) | `path`, `parent` (null at the home folder), `folders[]{name, path, repository}`: the folders in it, hidden ones left out. Only folders under the Mac user's home folder |
| `folders.clone` | `url` (a git URL), `parent` (a folder as `folders.list` gives it), `name?` (default: as git names it from the URL), `username?`, `token?` (an access token or password, when the server wants a sign-in) | `folder{name, path, repository}`: the repository, cloned into a new folder in `parent`, to add as a location. Takes as long as the clone: wait up to 15 minutes. Git never asks for a password: the Mac tries the user's git credentials, then the GitHub CLI's or Azure CLI's sign-in for those servers; with `token` it clones with it and git keeps it for later pulls. Fails with `sign_in` (a message to show as is) when the server still wants a sign-in: offer user name and token fields, and a link to make a token on the server; with `bad_params` and a message to show as is when the URL isn't a git URL, the folder exists, or git couldn't clone it |
| `folders.create` | `parent` (a folder as `folders.list` gives it), `name` | `folder{name, path, repository}`: the new, empty folder, to pick as a location or an instance's folder. Fails with `bad_params` and a message to show as is when the name is empty, has a `/`, starts with `.`, or the folder exists |

Saving:
- A new project needs a `title` and at least one location. `newId` (a new project only) is its folder id: lowercase
  letters, digits and dashes, not taken by another project or scope; left out, it comes from the title. A project's
  id can't change once made. Projects can't be deleted from the phone.
- A scope without `id` is new; its id comes from its title (or the `id` given, as for `newId`). `paths` must be
  locations of the project. `includes` names scopes of the same project by id, or a new scope in the same save by
  its title; `related` names scopes of other projects by id. Keys left out keep their value (a new scope: empty).
- The project-wide scope covers everything in the project, so leave its `paths` empty; a path another scope works
  in is dropped from it.
- Exactly one scope is `wide`; with none, a project-wide scope called Overview is added. Leaving out the old
  project-wide scope while another is `wide` deletes it, its entries moving to the new one.
- A scope of an existing project that is left out of `scopes` is **deleted**, and its entries move to the
  project-wide scope. Ask the user first.
- The Mac answers with `projects.changed` (and `index.changed`) to every phone, as it does after `project.select`
  and after any change to projects on the Mac.
- A project's folder can be a new one: make it with `folders.create`, then add it as a location.
- With `instance` set to another instance than the open one, the project goes into that instance's knowledge base;
  the open instance's projects don't change, and the Mac sends no `projects.changed`.

### Instances

A MindWheel **instance** is a knowledge base of its own: a folder on the Mac with its own projects and scopes, and
its own sessions, factories and tests on the Mac. The user keeps as many as they like (work and private, one per
client…). One is open at a time; `hello` names it.

| Method | Params | Result |
|---|---|---|
| `instances.list` | | `current` (the open instance's id), `instances[]{id, name, path, exists, projects}`: `path` starts with `~` for the home folder, `exists` is false when its folder is gone, `projects` is how many projects it has |
| `instance.create` | `name`, `path` (a folder under the home folder: new, empty, or a knowledge base already), `open?` (true: switch to it as `instance.switch` does) | `id`, `switching` (true when it opens it). Fails with `bad_params` and a message to show as is (the name is taken, the folder holds other files…) |
| `instance.switch` | `id` | `switching`: true when the Mac now restarts MindWheel on that instance, false when it was open already. Fails with `unavailable` where the computer can't switch from the phone |

After `switching: true` the connection closes while MindWheel restarts on the Mac (a few seconds). Reconnect with the
backoff above; the new `hello` names the instance and its `scopes[]`. Forget the current scope when it isn't among
them, and refresh what is on screen. Renaming and removing instances is done on the Mac.

### Actions

Everything in MindWheel on the Mac can be done through the same action layer the Mac's buttons, voice and Claude
sessions use, so a change made from the phone shows on the Mac at once.

| Method | Params | Result |
|---|---|---|
| `actions.list` | | `areas[]` (area titles in display order), `actions[]`: `name, area, about, risk (read/write/destructive/external), input` (JSON schema), and `confirmsRisky` |
| `action.run` | `name`, `params{}`, `voice?` (true when said out loud) | `status` (`done`/`needs_confirmation`/`failed`), `speech` (one or two sentences to show or speak), `data?`, `token?` |
| `action.confirm` | `token` | as `action.run` |
| `action.cancel` | `token` | `status: cancelled` |

`needs_confirmation` comes for destructive actions (deleting, stopping) and writes to an outside tool (Azure DevOps,
Jira, GitHub, sending messages): ask `speech` (by voice when talking), then `action.confirm` on yes or
`action.cancel` on no. Tokens expire after two minutes.

Action names are grouped by a dot prefix (`factory.*`, `meeting.*`, `pr.*`…), and each has an `area`: a short group
title such as `Factories` for a generic action browser on the phone. Build that browser from `actions.list`: group by
`area` in the order of `areas[]`, show `about`, and build a form from `input` (types `string`, `integer`, `number`,
`boolean`, `array` of strings, `object` (JSON: a text field will do, or a screen of its own such as `tracker.rules`'s editor); `enum` gives the choices; `required` lists the required ones). Never hard-code the
list; the Mac adds actions over time. The areas and what they hold are in [Action areas](#action-areas).

### Assistant

A general Claude session that can do anything MindWheel can, through the same actions as below (it asks before risky
ones), and uses `kb` for the rest. Use it when the user doesn't know where something is: "start a meeting and
transcribe it", "make a factory for the bugs in Billing", "what did we decide about login?". It is an ordinary Plan
session: it shows in the Mac's session list (Plan → Sessions, under Assistant), in `sessions.list` with
`role: "assistant"`, and can be continued from either side. On the Mac: File → New Assistant Session (⌥⌘A).

| Method | Params | Result |
|---|---|---|
| `assistant.open` | `scope?`, `new?` (true starts a fresh one) | `session` (as in `sessions.list`), `created` (true when it was just made) |

Without `new` it returns the most recent assistant session that isn't archived (in `scope` when given), and makes one
when there is none. Then:

1. `session.get` with `id` (and `since` = items already shown) for the conversation.
2. `session.send` with `id` and `text` for each message the user types or says.
3. On `session.changed` for that id, `session.get` with `since` again. `busy: true` means it is still answering.

When the assistant needs a yes (deleting, stopping, writing to the tracker or GitHub), it asks in its reply; the user
answers in the chat ("yes"). There is no token on the phone's side here. A "New conversation" button calls
`assistant.open` with `new: true`. To start a fresh assistant session only once the user has said something, call
`session.new` with `space: "plan"`, `assistant: true` and the first `message` instead (Mac 2026-11-24 and later; an
older Mac makes an ordinary Plan session).

### Factory editor

A factory's whole configuration, for a full editor on the phone. `rules` uses the same keys the Mac stores:

| Key | Type | Meaning |
|---|---|---|
| `scopes` | string[] | Scope ids it takes work from (at least one; from `options.scopes`) |
| `assignedToMe` | bool | Items assigned to the user |
| `unassigned` | bool | Unassigned items too (assigned to the user first) |
| `pbis`, `bugs` | bool | Which kinds (at least one) |
| `sprint` | string | `current`, `currentAndNext`, `any` (`options.sprint`) |
| `resumeStarted` | bool | Also the user's items already in progress that no session works on |
| `newWorkItems` | string | `never`, `propose`, `create` (`options.newWorkItems`) |
| `questions` | string | `whenUnsure`, `checkpointsOnly`, `never` (`options.questions`) |
| `defaultStrategy` | string | A strategy slug; `""` = one session without a strategy (`options.strategies`) |
| `strategyRules` | object[] | Exceptions, first match wins: `{id?, match, value, strategy}`; `match` from `options.strategyMatch`; `value` (a tag or words) is needed when that choice has `needsValue` |
| `checkpoints` | string[] | Checkpoint ids where it stops to ask (`options.checkpoints`) |
| `customCheckpoints` | object[] | The user's own moments to ask: `{id?, title, instruction, on}` |
| `askTexts` | {string: string} | Changed wording per ask point: `unsure`, a checkpoint id, or `custom:<id>`; leave a key out for the default text |
| `openPRs`, `completePRs` | bool | Open pull requests; also complete (merge) them |
| `mergeToMain` | bool | Without pull requests (`openPRs` false): merge each finished item into the default branch and push it. Offer the four ways as one choice, from `options.delivery[]{id, title, summary, openPRs, completePRs, mergeToMain}`: picking one sets the three keys as it has them |
| `askBeforeDone` | bool | Default false: an item whose work is merged moves to Done by itself. True: the factory asks first, with a `factory.answer` question (see [Factory board](#factory-board)). Mac 2026-12-18 and later; missing on older Macs (treat as false) |
| `maxParallel` | int | Work items at once (`options.maxParallel`) |
| `duration` | string | `untilStopped`, `hours`, `until` (`options.duration`) |
| `hours` | number | For `duration: hours` |
| `until` | string | ISO 8601 date-time with zone, for `duration: until`, e.g. `2026-11-23T18:00:00Z` |

`questions: never` turns asking off; `whenUnsure` also asks when unsure (the `unsure` ask point); `checkpointsOnly`
asks only at the ticked checkpoints and custom ones.

Saving: unknown keys and `null` values are ignored, keys left out keep the factory's current value (a new factory:
the default from `factory.config.get`), and `strategyRules`/`customCheckpoints` items without a valid `id` get one.
A value of the wrong type fails with `bad_params` and a message naming the key (`rules.maxParallel isn't valid.`).

| Method | Params | Result |
|---|---|---|
| `factory.config.get` | `id?` (none: the defaults for a new factory) | `factory` (`{id, name, status (never/running/paused/windingDown/stopped), running}`, or `null` for a new one), `name` (its name, or a suggested one for a new factory), `rules{}`, `problems[]` (what stops it from starting; empty when it can), `options{}` |
| `factory.config.save` | `id?` (none or `""`: create), `name`, `rules{}` | `id`. Fails with `bad_params` whose `message` is the problems joined by spaces (no scope, nothing to ask at, an exception without a value, an end time that has passed), to show as is. Changing a running factory tells its sessions at work |
| `factory.config.delete` | `id` | `deleted`. Stops it first when it runs. Ask the user before calling |

`options`:

```json
{
  "scopes": [{"id": "billing", "title": "Billing"}],
  "strategies": [{"slug": "", "title": "No strategy (one session)"}, {"slug": "tdd", "title": "Test first"}],
  "checkpoints": [
    {"id": "planReady", "title": "When the plan is ready, before writing code", "detail": "…", "requires": []},
    {"id": "beforePR", "title": "Before opening a pull request", "detail": "…", "requires": ["openPRs"]},
    {"id": "beforeComplete", "title": "Before completing (merging) a pull request", "detail": "…", "requires": ["openPRs", "completePRs"]},
    {"id": "beforeMerge", "title": "Before merging into the default branch", "detail": "…", "requires": ["mergeToMain"], "unless": ["openPRs"]}
  ],
  "unsureAsk": {"id": "unsure", "title": "When it's unsure about something that matters", "instruction": "…"},
  "sprint": [{"id": "current", "title": "Current sprint"}],
  "questions": [{"id": "whenUnsure", "title": "Ask when unsure, and at the checkpoints"}],
  "newWorkItems": [{"id": "propose", "title": "Propose them for my approval"}],
  "duration": [{"id": "untilStopped", "title": "Until I stop it"}],
  "strategyMatch": [{"id": "tag", "title": "Tagged", "needsValue": true}],
  "maxParallel": [1, 2, 3, 4, 5, 6, 8, 10],
  "delivery": [{"id": "mergeToMain", "title": "Merge into main when done; no pull request", "summary": "…",
                "openPRs": false, "completePRs": false, "mergeToMain": true}]
}
```

`scopes` lists only scopes with a tracker. A checkpoint whose `requires` keys aren't all true in `rules`, or one of
whose `unless` keys is true, doesn't apply: grey it out. Start, pause, resume and stop with the `factory.*` actions; `factories.status` lists them, and
`factory.changed` tells when one changed.

### Factory board

`factory.board` (`factory`, `refresh?`) is the board the Mac shows for one factory, for a phone to show the same:
five lanes, Up next, Working, Needs you, In review, Done, in that order, each with its cards. It answers with what
the Mac knows; where each item's code is comes from git and the pull requests (GitHub with `gh`, Azure DevOps with
`kb pr list`), asked at most once a minute, and at once with `refresh: true`, which also fetches from the remote. When
they say something new, `factory.changed` follows. (Macs before the `intake` feature waited for them before they
answered.) Done has the latest 30 cards, with `more`; `done` (a number) asks for that many. Its `data`:

- `factory`: as in `factories.status`. `summary`: what it does now, in a sentence ("Running: 2 of 3 places in use, 1
  waits for you, 13 in review."). `rules{openPRs, completePRs, mergeToMain, maxParallel, delivers}` (`delivers`: what happens to the
  code, in a sentence). `checked?`: when git was last asked (seconds since 1970).
- `main{branch, inMain[], waiting[], branchOnly[], text}`: the factory's work against the default branch, by work
  item number, and `text`, a few sentences on what testing the default branch gives. Show it with the board (the phones have it below the lanes):
  it answers "what's in main?".
- `lanes[]`: `id (upNext/working/needsYou/review/done), title, caption, count, cards[], empty, more?` (`empty`: what
  to say when it has no cards; `more`: Up next or Done has that many more than it lists).
- `preparing?` (Macs with the `intake` feature): tasks handed over with `work.create` `accept` that aren't work items
  yet: `count`, `text?` ("3 tasks are being prepared and will be added soon", to show as is above the lanes),
  `items[]{request, title, making}`, and `failed[]{request, title, error}`, those that couldn't be made: offer Try again
  (`work.retry`) and Dismiss (`work.dismiss`) with its `request`. Missing when there are none.
- A card: `workItem, title, scope, kind (task: the factory works or worked on it; next: it would take it), lane, bug,
  url?` (the work item in the tracker), `strategy?`. A `next` card adds `unassigned, continues` (it is already in
  progress), `queued` (the user queued it: it comes first; show a "Queued" chip, and offer Unqueue with
  `factory.queue` `remove: true`), `starting` (a place is free and it takes this one within seconds: show a green
  "Starting" chip first; missing on older Macs, meaning false). A `task` card adds `started, finished?, outcome?, active, busy, now?` (what it does now, or how it
  ended, in a line), `session?, sessionTitle?, helpers?` (how many more sessions work with it), `questions,
  answeredForYou`, and:
  - `waits?`: why it is in Needs you. `kind` is `question` (the factory asks: answer with `factory.answer`
    `question`), `session` (its session ended with a question: send the answer with `session.send`), `blocked`
    (it was refused something it needs: open the session) or `review` (the factory opens pull requests but leaves
    completing them to the user, and this one is open: `pr{number, url, title}`; answer with `factory.review`, see
    below). With `text` and `options[]`. A `session` wait whose question shows something to look at has
    `previews{id, titles[]}` (as on `session.get` items): offer Show beside the options.
  - `canFinish?: true` (Mac 2026-12-17 and later): the card waits in In review or Needs you and its session isn't
    working, so the user may move it to Done by hand (its code is merged already, or nothing more is needed): show
    "Move to Done", calling `action.run` `factory.item.done` `{factory, work_item}`; its data `text` says what
    happened. The task finishes, its open questions close, its session is told to close the work out, and the card
    stays in Done. A `question` wait whose text names images or web pages has `previews{id, titles[]}` too.
  - `state` and `stateText` (Mac 2026-12-18 and later): what its session does, the same for every card. `state` is
    `working` (its session runs a turn now: pulse its dot, and show `stateText`, "Working" or "Working: <what>"),
    `needsYou`, `limit` (a usage limit stopped it; it carries on by itself), `paused` (the factory is paused),
    `idle` (its session is open but nothing runs and nothing asks), `stopped` (its session isn't running) or `done`
    (the task finished). Only `working` is working: show the others' `stateText` ("Idle: nothing runs and nothing
    waits for you", "Waits for its pull request to be merged") instead of a working indicator, except in Working on
    Macs with the `intake` feature: there the card says Working, with `hold` beside it.
  - `hold?` (Macs with the `intake` feature): on a card in Working whose session runs nothing right now, why it is on
    hold for a little while ("On hold: usage limit", "On hold: waiting for its helpers", "On hold for a moment"). The
    card still says Working; show `hold` as a badge beside it. Nothing in Working waits for the user: a session that is
    signed out of Claude, or went quiet for three minutes before its work was done, is in Needs you, the second with a
    `session` wait, `stopped: true` and the option "Carry on" (sent to the session like any other option).
  - A `session` wait has `options` whenever its question has some (also a plain list it asks to pick from), `multi?`
    when several may be picked, and, when it asks whether to move its work item, `trackerAsk` (as on `sessions.list`:
    show the work item card and answer it with `session.tracker`; its `options` are there for a card that doesn't
    know `trackerAsk`, see [Work items on the board](#work-items-on-the-board)). A `blocked` wait has `denials[]`. A factory question answered in the session
    itself (`session.send`) is answered: it leaves the board (Mac 2026-12-18 and later).
  - `landing?`: where its code is. Left out while it isn't known, and in Working unless it has reached a pull
    request or the default branch (Mac 2026-12-18 and later; older Macs sent `unknown`, shown as "Not known": show
    nothing for it). `state` is one of `main` (merged into the default branch), `mergedElsewhere`,
    `pullRequest`, `closed` (closed without merging), `pushed` (a branch, no pull request), `local` (not pushed),
    `nothing` or `unknown` (no copy of the repository on the computer). With `title` (a few words for a chip),
    `detail` (a sentence: where it is and what testing the default branch gives), `main`, `inMain`, `branch?`,
    `pr?{number, url, state (open/draft/merged/closed), base}`, `after?{number, branch}` (its pull request
    targets that one's branch, so it reaches main after that one; from 2026-12-18 also on `mergedElsewhere` when
    it was merged into the branch of a pull request that is still open), `unpushed?`, `uncommitted?`.

A finished item whose pull request is still open is in In review, not Done; Done is what is merged or closed.
Put an item back with `factory.item.requeue`, and skip one in Up next with `factory.item.skip`.

A task finishes by itself once its code is merged into the default branch with nothing of it left on the Mac
(`outcome` "Merged into main") while its session has nothing to do or answer; the session is told to close the work
item out. Since 2026-12-17 a pull request merged into the default branch finishes it even when its copy still has
leftovers or it asked something meanwhile (the question closes, quietly). Since 2026-12-18 it also finishes when its
pull request merged into the branch it targets (a develop or release branch: `outcome` "Merged into develop"),
unless that branch waits in an open pull request of its own (`landing.after`); when its branch was squash-merged
without a pull request the Mac knows of; and when its worktree was removed after the merge (the Mac looks in the
scope's repository). The Mac reads Azure DevOps pull requests again every two minutes while work waits on one, so a
merge is seen without its window in front. **Asking first** (`rules.askBeforeDone`, Mac 2026-12-18 and later): a
merged task doesn't finish but asks, once, with an ordinary factory question: the card is in Needs you with `waits`
`{kind: "question", question, text ("#7 “Login” is merged into main. Move it to Done?"), options: ["Move to Done",
"Keep in review"]}`. Show the options as buttons and the usual field for an answer in the user's own words; answer
with `factory.answer`. "Move to Done" finishes it; "Keep in review" keeps it in In review (with `canFinish`, so Move
to Done stays offered) and it isn't asked again; the user's own words go to its session and keep it in review too.
Dismissing the question moves it to Done. Factory questions a session asks without options that are answered with a
yes or a no ("Should I…?") get `options: ["Yes", "No"]` from 2026-12-18. **Reviews** (Macs with the `factoryReview` feature): when the factory's rules open pull requests but don't
complete them, an open (not draft) pull request puts its card in Needs you with `waits.kind: review` until it is
merged. Answer with `action.run` `factory.review` `{factory, work_item, decision, note?}`: `approve` (completes it as
soon as its checks pass), `changes` (with `note`: sent to its session, which pushes to the same pull request),
`claude` (starts a review session; the data has its `session`), `others` (someone else reviews it: it stops asking
and waits in In review). Offer Open (the `pr.url`) beside them; Ask for changes takes a line of text. Queue work items
(`factory.queue` `factory`, `work_items[]` as strings, `remove?`) to have the factory take them first; new tasks are
made and queued in one go with `work.create` `factory`. `factory.queue` needs the `control` permission from others.

### Notes, suggestions and sharing

Plan has a **Notes** section (`notes`, a KB section like the others: `entries.list`, `entry.get`, `entry.new`): the
user's notes that don't fit anywhere else yet. Notes are private by default. `fields.status` is `open` or `filed`
(everything in it has gone where it belongs).

Sessions, notes and reviews **suggest** what should go into the knowledge base (a fact, a decision, an idea, a
follow-up, a reference, an architecture note, a backlog item, a note): each suggestion is an inbox entry waiting for
the user. Show them where they came from, each with **Add** (`inbox.approve`) and **Dismiss** (`inbox.reject`):

- `session.get` has `suggestions[]` for the session: `{id, section, title, summary, reason}` (`section` is where it
  goes when added).
- `entry.get` has `suggestions[]` in the same shape for a note (and an idea or research), proposed from it.
- With more than one, offer **Add All** and **Dismiss All** (all the `ids[]` in one call).
- Each suggestion has a small note field. `inbox.approve` with `note` (one id) has Claude work the note into the
  suggestion, summarised, before it is added; it takes up to a few minutes and fails with nothing added when the
  rewrite fails (Mac 2026-12-16 and later; older Macs ignore `note`).

Every entry can be **private** (only in the knowledge base on the Mac) or **shared** (a copy in the project's
repository, part of its next commit and pull request). Making a shared entry private removes the repository's copy.

| Method | Params | Result |
|---|---|---|
| `entry.get` | `id` | as above, plus `sharing{state, title, shared, canChange, repo?}` (`state`: private/noRepository/uncommitted/unpushed/pushed/local/missing; `title` says it in words; `canChange` is false for inbox entries and in scopes without a repository) and `suggestions[]` |
| `entry.share` | `id`, `shared` (boolean) | `sharing` (as in `entry.get`) |
| `sharing.defaults` | `scope?` | `scope`, `repo?` (none: everything stays private), `defaults[]`: `{section, title, visibility}` (`visibility`: private/shared), for each kind of entry |
| `sharing.setDefault` | `scope?`, `section`, `visibility` (private/shared), `applyExisting?` (true also changes the entries already there) | `changed` (how many existing entries changed) |

### Skills, plugins and tools

What the session's AI (`hello.brain`) can use, managed from the phone as on the Mac. With a brain that has no
plugins (Codex), the plugin methods fail with `unavailable`.

| Method | Params | Result |
|---|---|---|
| `skills.list` | `session?`, `scope?` | `skills[]`: `{name, command, description, source, plugin?, location?, scope?, editable, argumentHint?}`. `command` is what to type (`/mindwheel:idea`), `source` is plugin/user/project/command (command: Claude Code's built-in commands, such as `/usage`, are listed too, described); `argumentHint` is what goes after the command (`[on|off]`), when it takes something; `location` (user: for every project, project: only in the scope's repository) and `scope` are set for the user's own skills, which are `editable`. Typing `/` in a session's composer lists these, filtered by what follows the slash, in a scrollable list over the keyboard; picking one puts `command` and a space in the composer. A message that starts with a command shows the command marked in the conversation. |
| `skill.get` | `name`, `location`, `scope?` | `name`, `description`, `content` (the whole SKILL.md) |
| `skill.save` | `name`, `location`, `scope?` (for project), `content` | `saved`; a new name creates the skill |
| `skill.draft` | `description` (what it should do, in the user's words), `name?`, `location`, `scope?`, `content?` (the current text, when changing one) | `name`, `content`: the AI writes the SKILL.md (or changes `content` as described); not saved until `skill.save` |
| `skill.delete` | `name`, `location`, `scope?` | `deleted` |
| `plugins.list` | `available?` (true adds what the marketplaces offer), `query?` (filters those by name and description) | `plugins[]`: `{id, name, marketplace, version, scope, enabled, description?}`, `available[]`: `{id, name, marketplace, description?, installs?}`, at most 50, the most installed first (marketplaces offer thousands: let the user search) |
| `plugin.set` | `id`, `enabled` | `done` |
| `plugin.install` / `plugin.uninstall` | `id` | `done` (new plugins work in sessions started after it) |
| `mcp.list` | | `servers[]`: `{name, target, status (connected/needsAuth/failed/unknown), origin (user/claude.ai/plugin), removable}`, `connectorsURL?` (where the AI's account manages connectors; open it in the browser) |
| `mcp.add` | `name`, `url`, `transport?` (http/sse) | `done` |
| `mcp.remove` | `name` | `done` |

### Voice

The phone never stores an API key and never gets one back: it can send one the user types for the Mac to keep
(`voice.key.set`), and only learns whether the Mac holds one. It asks the Mac which engine to use:

- **keyless** (default): the phone recognises speech on the device, sends the text with `voice.say`, and speaks the
  `voice.sentence` events with its own text-to-speech as they arrive.
- **api**: the phone streams microphone audio to the Mac in `voice` binary frames and plays the `pcm24k` frames
  that come back. The Mac holds the real-time API connection and the key. When it fails (bad key, quota, network),
  the Mac sends `voice.fallback` and the conversation carries on keyless.

| Method | Params | Result |
|---|---|---|
| `voice.config` | | `engine` (`keyless`/`api`), `provider?`, `providerName?`, `model?`, `rate` (speech speed, 0.5–2), `voice?` (a voice name hint), `confirmsRisky`, `language` (`auto`/`da-DK`/`en-US`) |
| `voice.start` | `scope?`, `engine?` (`keyless` forces keyless), `session?`, `newSession?` (`{space: plan/build, assistant?, ask?, incognito?, factory?}`, the last three as for `session.new`) | `conversation`, `engine`, `session?`, `newSession?`. With `newSession` (and no `session`): live voice for a new session, as with `session` except that it has none yet; the first thing the user asks starts it (in `scope`), and the `voice.session` event names it. The result has `newSession: true` (an older Mac leaves it out and starts an ordinary conversation: end it and use on-phone live chat). With `session`: live voice in that work session through the voice API (only when `voice.config` says `api`; otherwise it fails with `unavailable` and the phone talks live on its own). The voice model talks as the session itself (in the first person, never as a go-between), sets the work going for what the user asks and says its progress and answer as they come; it answers questions about the conversation and where the work stands at once, also when voice starts again in a session. It never talks while the user speaks: progress and answers wait until their turn has been answered, and progress that later news makes old is dropped. When the user talks over it, it stops at once; the session's messages arrive as usual with `session.changed`. The session's transcript gets the whole conversation: what the user said (`role: user`, `spoken: true`), what the voice model handed over (`from.kind: voice`) and what it said out loud (`role: assistant`, `spoken: true`, `from.kind: voice`), so the chat shows it all and the `voice.transcript` events are only for what is being said right now. Requests made while the session works wait and go together (as for `session.send`); the voice model says when one waits, and when several are open it says which one an answer is for. Its progress and answers wait until it has finished a sentence, so it never cuts itself off. Stream audio and play it as for the API engine; on `voice.fallback`, end it and carry on with on-phone live chat |
| `voice.say` | `conversation`, `text` | `turn`, `queued` (true: the brain is still answering; this waits and goes after it, together with anything else said meanwhile, and its sentences come under this `turn` then). Macs before 2026-12-03 stopped the answer under way instead |
| `voice.interrupt` | `conversation` | `stopped`: the user talked over the answer; the Mac stops the turn and the phone stops speaking. Send it only once the recogniser heard words, not on sound alone: the phone's own speech coming back through the microphone must not stop it |
| `voice.end` | `conversation` | `ended` |
| `voice.test` | `provider?` (default: the one in use) | `ok` (boolean), `message` (for the user), `providerName?`: checks the voice API key the Mac holds |
| `voice.providers` | | `providers[]{id, name, available (works end to end; the others are listed for later), hasKey, keyPage (where to get a key), models[], model, voices[], voice}`, `active?` (the provider in use), `engine` (`keyless`/`api`, as `voice.config`) |
| `voice.key.set` | `provider`, `key`, `use?` (default true) | `saved`, `ok`, `message` (the key checked as `voice.test` does). The Mac keeps it on the Mac only; the phone forgets it once sent. With `use` (and an `available` provider), voice goes through that provider from now on |
| `voice.key.remove` | `provider` | `removed`; when it was in use, voice goes back to keyless |
| `voice.use` | `provider?` (absent or empty: keyless), `model?`, `voice?` | as `voice.config`. A provider the Mac holds no key for, or one not `available`, fails with `bad_params` |

| Event | Data | What to do |
|---|---|---|
| `voice.sentence` | `conversation, turn, index, text` (`index` starts at 0 in each turn) | Speak it (queue after the previous one) |
| `voice.done` | `conversation, turn, text` | The whole reply; listen again once speaking ends |
| `voice.action` | `conversation, name, status, speech, data?` | Show a card for what was done |
| `voice.error` | `conversation, message` | Say it briefly and listen again |
| `voice.transcript` | `conversation, role (user/assistant), text, final` | API engine: show the text. `text` is everything so far in that turn (a non-final one replaces the last), and the user's turn ends with a final one. The user's words come while they talk (Gemini) or, from OpenAI, word by word just after they stop. A reply's text runs ahead of its audio: to show it in step with the speech, reveal it as its audio plays. When the user cuts a reply off, its final text is only what was heard (ending in "…"), sent before `voice.clear` |
| `voice.state` | `conversation, state (listening/thinking/speaking)` | API engine: show the state |
| `voice.clear` | `conversation` | API engine: the user barged in; drop queued audio now |
| `voice.speech` | `conversation, speaking (boolean)` | API engine: the voice API hears the user talking (`true`) or they stopped (`false`); show that it listens to them. Nothing is said to them in between: notes about the work wait until their turn has been answered (Macs before 2026-12-23 don't send it) |
| `voice.session` | `conversation, session` | Live voice for a new session started it with the user's first request: show that session, with this conversation going on in it |
| `voice.fallback` | `conversation, reason (badKey/quota/network/keyLocked/other), speech, message?` | Speak `speech`, then carry on keyless in the same conversation; show `message` (why, and what to do). `keyLocked`: the Mac is waiting for its user to allow reading the key (macOS asks for the login password once, when MindWheel moves a key it kept in the Keychain); sending the key again with `voice.key.set` also fixes it. `message` quotes the provider's own words when it gave any |

### Testing and deliveries

The Mac builds and tests what sessions and factories make, and delivers builds and previews to the phone.

| Method | Params | Result |
|---|---|---|
| `test.status` | `scope?` | `targets[]`: `id, scope` (the scope whose set-up it is: the asked one, or for one that shows others the part it belongs to; Macs 2026-12-23 and later), `type, title, method, methodTitle, ready, unavailable?` (why this computer can't deliver it, e.g. an iPhone build on Windows), `checklist[]{id, title, status (ok/missing/unknown), required, help}` (`ready` is true when every `required` item is ok; the others, like Tailscale for away from home, don't block); `compatibility{checked, good, findings[]{title, detail, canStill, cannot}}`; `checking` (true while the computer's tools are still being looked at, right after it starts: what depends on them is `unknown`, not `missing`, nothing is `ready` yet; ask again in a few seconds); a phone gets only the targets it can try itself (Android: Android apps and websites; iPhone: iOS apps and websites), each with `kind` (apk/url/preview…: how it reaches the phone); `deliveries[]` (`id, scope, target, kind, title, state (building/ready/sent/installed/failed), created, number?, platform?, url?, size?, message?, session?, hasLog`: `number` counts a target's builds 1, 2, 3…; show it with `created` ("Build 12 · today 14:32") so builds can be told apart: a `building` one has nothing to install yet, a `failed` one says why in `message`; `session` is the session whose version was built; `hasLog`: `test.log` has its output, also while it builds; `diagnosis?`: for a `failed` one, see below; `step?`: while `building`, what the Mac is doing now ("Building the APK…"); `fixes?`: the build this one is the fixed version of; `versionName?`, `versionCode?`: the app's version as its build says (Android versionName/versionCode, iOS CFBundleShortVersionString/CFBundleVersion), only on app builds (`apk` and iPhone builds, never a website or preview); a new build of a target takes the place of the earlier one from the same copy of the code when that one failed, is the same version, or (`url`) points at the same dev server, and `test.removed` says so; `fix?{session, title?, state, next?, asked}`: a session was asked to fix this build with `test.fix`, `state` being `working`, `needsYou` (it asks the user something first: open the session), `stopped` (it stopped before it finished; telling it to go on brings the build), `building` (the fixed version, `next`, is building), `fixed` or `failed` (how `next` went)); `note?` (none of the scope's repositories is on this computer); per target `working?{step, since}` while a build of it runs (`since`: Unix seconds). `scopes[]` (the scopes whose builds `deliveries` lists) and `all` (true: every scope's; Macs 2026-12-23 and later, see [Only the selected scope](#only-the-selected-scope)). A scope that shows others (the Overview, a project-wide or combined scope) lists the targets of its parts, the scopes in it that build on their own; the first status of a scope detects its targets |
| `test.download` | `delivery` | `name, size, sha256, chunks`; then the file arrives as `file` binary frames |
| `test.log` | `delivery` | `log` (what the build and tests printed, the last 60,000 characters), `firstError?` (the first error line in it), `live` (true while it still builds: ask again every few seconds to follow it). `not_found` when the delivery has no log yet |
| `test.fix` | `delivery`, `text?` (what's wrong, in the user's words), `new?` (true: a new session even when the build's own could go on) | `session`, `title`, `continued` (true: the build's own session was asked), `speech`. Asks a Build session to fix a build that failed or that the phone couldn't install, with its log: the session whose version it was goes on, else a new one starts in the copy of the code it was built from. When that session finishes without a question for the user, the Mac builds the same target from it again and delivers it as usual, with `fixes` naming the broken build; meanwhile `test.status` shows the broken build's `fix`. A build that worked needs `text`. `failed` with a `message` when it can't (still building, no Claude on the Mac) |
| `test.sources` | `scope?`, `refresh?` (true: look again now) | `checked` (Unix seconds: when this was looked up; the Mac reuses a look-up for 30 s and answers at once then), `local{branch?, latest, title}` (what a build without a session builds: with `latest` (Mac 2026-12-09 and later, the default) the Mac fetches and builds the newest commit of the repository's main branch, named in `branch`, in a copy of its own, leaving the project's folder alone; otherwise the folder as it is, on `branch`; `title` says which, e.g. "The latest main"), `sessions[]{id, title, branch?}` (Build sessions working in their own copy of one of the scope's repositories). Takes a few seconds: it asks git. Pass a session's `id` as `session` to `test.deliver` to build its version; leave `session` out for the Mac's own |
| `test.installed` | `delivery`, `ok`, `message?` (what the package installer said) | `noted`. A failed install leaves the build `sent`, so it can be installed again, with `message` saying why in plain words (another app signed with a different key, a newer version on the phone) |
| `test.remove` | `delivery` | `removed`: the build and its files are gone from the list (`failed` while it is still building); every client gets `test.removed` |
| `test.send` | `delivery` | `sent`, `platform?`: the delivery goes again, as the `test.delivery` event, to the phones of its platform (all phones when it has none), with a push to those not connected. For a desktop client, which shows `apk` and `testflight` deliveries but never installs them: its "Send to phone". |
| `preview.get` | `delivery`, `path` | `mime`, `base64`: one file of a preview page; load previews in a web view that fetches every request this way. A backend preview's "try a call" panel asks for `try?method=GET&path=/x&body=…`, which the Mac makes against the local service and answers as text |
| `review.list` | `scope?` | `cards: []`: review cards are gone (Mac 2026-12-09); kept so older apps get none |
| `review.respond` | | `speech`: says builds aren't approved any more |

When a build fails, `diagnosis{title, detail, fixes[]}` says why in plain words and what to try, from what the build
printed: "Another build is in the way", "The build couldn't find its tools", "It took too long", "The code doesn't
compile"… `fixes` are, in the order to offer them:

| Fix | Button | What it does |
|---|---|---|
| `retry` | Build again | `test.deliver` for the same target |
| `repair` | Fix testing | the `test.repair` action: stops builds that hang, Gradle's background processes and dev servers, reads the Mac's shell settings (PATH, JAVA_HOME, the Android SDK) again and looks at its tools again |
| `restart` | Restart MindWheel | [Restarting MindWheel from the phone](#restarting-mindwheel-from-the-phone) |

While a target builds, offer "Stop" (the `test.stop` action) and "Show output" (`test.log`, which has what it has
printed so far). Asking `test.deliver` for a target that is building fails with a message saying what it is doing
and since when. Keep "Fix testing" and "Restart MindWheel" reachable on the Test screen even when nothing failed, in a
Troubleshooting section, for when it misbehaves in a way it can't tell.

| Event | Data | What to do |
|---|---|---|
| `test.delivery` | `id, scope, target, kind (apk/url/preview/testflight), title, created, number?, url? (kind url: open it), size?, platform? (android/ios), fixes?` (the build it is the fixed version of), `versionName?, versionCode?` (as in `test.status`) | `apk`: `test.download`, check the SHA-256, install with the package installer, then `test.installed`; a phone that asked for `fixes` with `test.fix` installs it by itself. `url`: open in the web view or browser; on an iPhone an `itms-services://` link installs an ad hoc build. `testflight` (iPhones only): the build was uploaded to TestFlight; open the TestFlight app (`url`, else `itms-beta://`). `preview`: open `preview.get` path `index.html` |
| `test.removed` | `id` | Drop that build from the list: removed with `test.remove`, or replaced by a newer build of its target |

### Meetings

| Method | Params | Result |
|---|---|---|
| `meeting.start` | `scope?`, `title?` | `meeting` (an entry id) |
| `meeting.line` | `meeting`, `text`, `speaker` (`Room`/`You`), `language?` | `added` |
| `meeting.note` | `meeting`, `text` | `added` |
| `meeting.stop` | `meeting` | `stopped`; the Mac writes suggestions for review (see below) |
| `meeting.get` | `meeting` | `title, notes, transcript[]{time, speaker, text}, summary?, state (live/summarising/done)`, `stage` (`prepare`/`live`/`summarizing`/`review`/`filed`), `review?` (in `review`, see below) |
| `meeting.review.set` | `meeting`, `item`, `accept` (boolean) | `accepted`: accept or reject one suggestion |
| `meeting.review.edit` | `meeting`, `item`, `text?`, `title?`, `summary?` | `saved`: `text` is the summary's or a part's text, or a proposal's body; `title` a part's topic or a proposal's title; `summary` a proposal's one line |
| `meeting.review.ask` | `meeting`, `text` (what was missed: "add what we said about X") | `asked`; the Mac looks again in the transcript and notes, adds what it finds as more suggestions, and sends `meeting.changed` |
| `meeting.file` | `meeting`, `keepTranscript?` (boolean, default true) | `filing`: creates the accepted suggestions only, and sends `meeting.changed` when done (`stage` `filed`) |
| `meetings.notes` | `scope?` (none: every project), `kind?`, `from?`, `to?` (ISO dates; `to` defaults to `from`), `query?`, `limit?` | `kinds[]{key, title, count}` (the kinds with notes within the dates and query, in order, `other` last; picking `kind` doesn't change them), `notes[]{id, title, date, start?, scope, kind, kindTitle, summary, notes, preview}` (newest first; only meetings with a summary or notes; `summary` and `notes` are Markdown, `preview` their first lines as plain text), `total`. `kind` is one of `standup, refinement, planning, retrospective, review, alignment, oneOnOne, other`, read from the meeting's title. Mac 2026-12-09 and later |
| `meeting.notes.save` | `id`, `summary?`, `notes?` (at least one) | `saved`, `note` (as in `meetings.notes`): writes the meeting's summary or notes; prep, questions and transcript stay |

Screenshots during a meeting go as `screen` binary frames; the Mac reads them for the notes.

The transcript is kept apart from the notes: `notes` and `summary` never contain it, and `transcript[]` has every
line (also after the meeting). After `meeting.stop` the Mac writes suggestions; nothing is saved into the meeting or
the knowledge base until the user accepts it. In `stage` `review`, `review` is
`{summary?{id, text, accepted}, parts[]{id, title, text, accepted}, proposals[]{id, project, section, kind?, title, summary, reason?, fromTranscript, accepted}, keepTranscript, looking, reply?}`:
`summary` the suggested notes (null for a meeting reviewed before this existed: its `summary` is edited in place),
`parts` what the conversation added that the notes don't have, each a topic, and `proposals` the entries to create
(`section` `decisions`, `facts`, `followups`, `ideas`, `architecture`, `references`, `notes` or `backlog`, with
`kind` `pbi`/`bug` for backlog). Every suggestion starts accepted. `item` names one: `summary`, a part's `id`
(`part:<n>`), or a proposal's `id`. `looking` is true while the Mac looks again, and `reply` says what the last look
found. `meeting.file` writes the accepted summary and parts as the meeting's summary, approves the accepted proposals
and drops the rest; accepted backlog items wait on the Mac to be created in the tracker.

### Push notifications

An iPhone can't keep the connection open in the background, so the Mac also tells it through Apple's push service
(APNs) when something needs the user. The Mac holds the APNs key (Settings → Remote: key file, key ID, team ID); the
phone only sends its device token.

| Method | Params | Result |
|---|---|---|
| `push.register` | `token` (APNs device token, hex), `environment` (`sandbox`/`production`), `topic` (the app's bundle id) | `registered`. `token: ""` stops pushes to this phone |

The Mac pushes, to registered phones that aren't connected right now, when a factory asks a
question, or a session starts to need the user. The payload's `aps.alert` has a title and body to show, and the
MindWheel's name as `subtitle`; `route` and `id` say where tapping it leads (`test`, `factories`, `session` with
`id`, `entry` with `id`), `scope` whose it is and `mindwheel` which MindWheel sent it (Macs 2026-12-23 and later): a
tap switches to that MindWheel, and to `scope` when the selected one doesn't show it. A Mac without a key
answers `push.register` with `registered: false` and a `message`; the phone carries on without push.

### Notifications

MindWheel's own notifications (the Mac's notification centre, Windows' toasts through `platform.notify`) go through
the user's rules first. Each has a kind; the defaults cover only what matters:

| Kind | Default | When |
|---|---|---|
| `needsYou` | on | A session asks the user something |
| `permission` | on | A session was refused a command |
| `factoryQuestion` | on | A factory asks |
| `reviewReady` | on | A review session asks again after the author moved the pull request on |
| `prComments` | on | Others commented on one of the user's pull requests; its session asks how to answer |
| `buildFailed` | on | The build of one of the user's pull requests failed |
| `limit` | on | The usage limit is reached (also in quiet hours) |
| `workItemAsk` | on | A session asks whether to move its work item on the board (`trackerAsk`) |
| `prMerged` | off | One of the user's pull requests was merged or closed |
| `sessionDone` | off | A Build session ended its turn without a question |
| `factoryDone` | off | A factory finished a work item |
| `errors` | off | MindWheel's errors and reports |

The title is the session's or factory's name, the body one sentence ("Asks: Should the cart use the coral accent?",
"2 new comments from Dana on !4211. It asks how to answer."). `action` is where a click leads: `session:<id>`,
`factory:<id>` or `prs`.

`notifications.rules` gives the rules for a settings screen: `kinds[]{id, title, detail, on, defaultOn}`,
`onlyInBackground` (only while MindWheel isn't the app in front; true), `perSessionMinutes` (at most one per session in
that many minutes, 0 for no limit; 10), `minuteChoices[]` (numbers for a picker), `quietHours` (false), `quietFrom` and
`quietTo` ("22:00", "07:00", local time on the computer MindWheel runs on), `mutedScopes[]` (scope ids),
`projects[]{scope, title}` and `available` (false where this computer can't show notifications). `set` changes what it
gives, fields left out keeping their value: `{"kinds": {"sessionDone": true}, "onlyInBackground": false,
"perSessionMinutes": 5, "quietHours": true, "quietFrom": "22:00", "quietTo": "07:00", "mutedScopes": ["shop"]}`.
`test: true` sends a sample past the rules. Within the per-session window, a newer `needsYou` or `permission` for the
same session replaces the one still showing; anything else waits for the window to pass. Quiet hours hold back
everything but `limit`. Show the kinds as toggles with `detail` under each, then "Only when MindWheel isn't in front",
the per-session limit as a picker, quiet hours as a toggle with two time pickers, muted projects as a multi-select, and
"Send a Test Notification".

When others comment on one of the user's pull requests, its quiet Build session (not working, not asking, not
archived) is told: it sums up each open thread in a line and asks with a choices block of the `pr.comments.handle`
modes' titles ("Go Through Them with Me", "Handle Simple Ones, Ask Me the Rest", "Handle All Without Asking") plus
"Show me the comments first" and "Later". Answering one of the modes with `session.send` runs that mode, as
`pr.comments.handle` does. A session that is busy hears about it once it is quiet.

## Events

| Event | Data | What to do |
|---|---|---|
| `session.changed` | `id, count, busy, state, scope` (`scope`: Mac 2026-12-23 and later) | If that session is open, `session.get` with `since`. Coalesced per session (see [Connection](#connection)): the last one always carries the latest `count`. Refresh a list with `sessions.list` `since` (its last `version`) at most once a second |
| `index.changed` | | Refresh lists on screen |
| `projects.changed` | | Projects, locations or scopes changed: `hello` again for `scopes[]`, and refresh an open project editor with `projects.config.get` |
| `factory.changed` | `id, status, scopes[]` (`scopes`: the scopes it works in; Mac 2026-12-23 and later) | Refresh factory status (`action.run` `factories.status`) |
| `usage.changed` | as `usage.get` | Usage was reported, or a limit was reached or lifted: update the usage shown, and the limit banner and message boxes |
| `meeting.changed` | `meeting, state` | If that meeting is open, `meeting.get` |
| `voice.changed` | as `voice.config` | The voice settings or key changed on the Mac: use these from now on, and show which engine (`providerName`, or on the phone) the next conversation uses |
| `skills.changed` | | Skills, plugins or tools changed: refresh those lists |
| `network.changed` | | Owner's phones: people, join requests or connections changed; `network.get` again |
| `factories.changed` | | Guests: what they may see or do changed; `factories.shared` again |
| `join.decided` | as the `join` answer | Guests: the owner let them in or not |
| `factory.requests.changed` | `id, factory, status, pending` | A task request was made, decided or withdrawn: `factory.requests` again (see [Task requests](#task-requests)) |
| `outside.changed` | | The sessions found outside MindWheel changed (found, carried on, ignored or shown again): `outside.list` again |
| `claude.signIn.changed` | as `claude.signIn.get` | Claude's sign-in changed: it is needed, a sign-in moved on, or it is over. Update the sign-in item and card; see [Signing Claude in again](#signing-claude-in-again) |
| `app.update.progress` | `version, phase, fraction?, message` | An update of MindWheel runs: see [Updating MindWheel from the phone](#updating-mindwheel-from-the-phone) |
| `requests.waiting` | `requests[]{id, method, seconds, started}`, `busy` | Only to the phone whose requests they are. Some of its requests have waited over 4 seconds; again every 5 seconds until they are answered. See [Connection](#connection) |
| `work.progress` | `progress` (the token sent with `work.create`), `step` (`creating`, `created`, `failed`, `queued`, `started`), `done`, `total`, `title?`, `id?` (the work item made), `error?`, `factory?`, `text` (to show as is) | Only to the phone that asked. `work.create` moved on: show `text` and `done` of `total` where the tasks are being made, and what was made so far, until its answer comes. `creating` comes before each task; `queued` and `started` after all of them |
| `work.finished` | `request`, `count`, `preparing`, `finished`, `created[]{id?, title}`, `failed[]{title, error}`, `factory?`, `factoryName?`, `text` (to show as is) | Tasks handed over with `work.create` `accept` are all made, or couldn't be. To every phone and the Windows shell. Failed tasks without a `factory` are on no board: `work.status` has them |

## Action areas

Every action, by area, in the order `actions.list` gives them (`risk`: `read` changes nothing, `write` changes
MindWheel, `destructive` and `external` answer `needs_confirmation` first). A `?` marks an optional parameter; `scope`
means the current project when left out. Read `actions.list` at run time for the exact JSON schemas; this list is for
planning screens. Every result has `speech` (show it, or speak it when talking); the `data` that screens need is
described after the tables.

### Overview

| Action | Risk | Params | Does |
|---|---|---|---|
| `overview` | read | `scope?` | What needs the user now: proposed facts, open follow-ups, their work items, factories and sessions waiting. |
| `projects.list` | read |  | The user's projects (scopes) and which one is current. |
| `project.select` | write | `scope` | Make a project the current one on the Mac. |
| `app.show` | read | `screen`, `id?` | Bring the Mac app to the front on a screen, an entry, a factory or a session (`ready`: Build's Ready to Start). |
| `sync.all` | write |  | Sync everything: knowledge base, tracker, pull requests and calendar. |
| `stats.summary` | read | `days?`, `scope?` (only what that scope shows) | What happened each day lately: sessions started, messages sent, questions answered, factory items done, pull requests merged, builds that worked and failed. `data` is as the `stats.summary` method's answer. |

### Knowledge

| Action | Risk | Params | Does |
|---|---|---|---|
| `knowledge.search` | read | `query`, `scope?` | Search facts, decisions, meetings, follow-ups and notes. |
| `entries.list` | read | `section`, `query?`, `tags?` (list), `limit?` (integer), `scope?` | Entries in one section, newest first. |
| `entry.read` | read | `id` | Read one entry (fact, decision, meeting, follow-up…) in full, to answer or summarise. |
| `entry.create` | write | `section`, `title`, `summary?`, `body?`, `tags?` (list), `fields?` (list), `scope?` | Write a new entry: a decision, fact, architecture note, idea, reference note… |
| `entry.update` | write | `id`, `title?`, `summary?`, `status?`, `field?`, `value?`, `body?`, `append?` | Change an entry: title, summary, status, a field, or its text (replace or add to the end). |
| `entry.delete` | destructive | `id` | Delete an entry from the knowledge base. |
| `entry.move` | write | `id`, `to` | Move an entry to another project. |
| `entry.tags` | write | `id`, `tags` (list) | Set an entry's tags. |
| `entry.scopes` | write | `id`, `scope`, `add` (boolean) | Add or remove another scope an entry belongs to. |
| `entry.share` | write | `id`, `shared` (boolean) | Share an entry with the team (into the repository's knowledgebase folder) or make it private. |
| `entry.ask` | read | `id` | Open the Ask window on the Mac about an entry. |

### Facts

| Action | Risk | Params | Does |
|---|---|---|---|
| `facts.list` | read | `scope?`, `limit?` (integer) | Confirmed facts, newest first. |
| `facts.proposed` | read | `scope?` | Proposed facts waiting for the user's yes or no. |
| `fact.approve` | write | `id` | Approve a proposed fact. |
| `fact.decline` | write | `id` | Decline a proposed fact. |
| `fact.propose` | write | `title`, `body?`, `reason?`, `scope?` | Propose a new fact for the user to approve. |
| `fact.links` | read | `id` | The facts linked to a fact. |
| `fact.link` | write | `id`, `other`, `remove?` (boolean) | Link two facts, or unlink them. |
| `fact.links.suggest` | write | `id` | Ask for links to other facts to be suggested (they show on the Mac). |
| `fact.change.resolve` | write | `id`, `how` (update/keep) | Answer a fact change: update the fact, or keep it as it is. |
| `fact.change.remove` | destructive | `id` | Answer a fact change with: no longer true. Removes the fact. |
| `quiz.round` | read | `count?` (integer), `scope?` | Make a few quiz questions from the facts, to check what the user remembers. |
| `quiz.answer` | write | `fact`, `correct` (boolean) | Record whether the user knew a fact in the quiz. |

### Follow-ups

| Action | Risk | Params | Does |
|---|---|---|---|
| `followups.list` | read | `filter?` (mine/waiting/all), `scope?` | Open follow-ups: on the user, waiting on others, or all. |
| `followup.create` | write | `title`, `kind?` (action/question), `owner?`, `due?`, `scope?` | Add a follow-up (an action or a question). |
| `followup.update` | write | `id`, `status?` (done/dropped/open), `note?`, `answer?`, `resolved_by?` | Change a follow-up: close it, drop it, reopen it, or add a note. |
| `followups.duplicates` | write | `scope?` | Look for duplicate follow-ups; proposals to merge show on the Mac. |
| `followup.merge` | destructive | `keep`, `other` | Merge one follow-up into another. |
| `followups.check` | write | `scope?` | Check whether open follow-ups were answered elsewhere (mail, chats, the tracker). |

### Discussions

| Action | Risk | Params | Does |
|---|---|---|---|
| `discussion.start` | write | `look_for`, `scope?` | Find a discussion in mail or chats and start tracking it. |
| `discussion.status` | write | `id`, `status` (open/parked/concluded), `outcome?` | Park, reopen or conclude a discussion. |
| `discussion.waiting` | write | `id`, `on` (me/others/nobody) | Say who a discussion waits on. |
| `discussion.refresh` | write | `id` | Check a discussion for new replies. |
| `discussion.file` | write | `id` | File what a discussion found into the knowledge base. |

### Ideas and Research

| Action | Risk | Params | Does |
|---|---|---|---|
| `idea.status` | write | `id`, `status` (new/exploring/shelved/done) | Set an idea's status. |
| `idea.turn` | write | `id`, `into` (backlog/fact/decision/followup/architecture/project) | Turn an idea into a backlog item, fact, decision, follow-up, architecture note or project. |
| `idea.brainstorm` | write | `id` | Brainstorm on an idea in a session. |
| `note.add` | write | `text`, `title?`, `scope?` | Write a note down. |
| `notes.list` | read | `scope?` | The user's open notes, newest first: `entries[]`. |
| `note.append` | write | `id`, `text` | Add to a note the user already has. |
| `tasks.list` | read | `scope?`, `kind?` (task/pbi/bug/feature/all, default task), `done?` (boolean) | Items in MindWheel's own tracker: `items[]{id, kind, title, state, parent}`. A scope tracked in Azure DevOps, Jira or GitHub answers that it uses the backlog actions. |
| `task.create` | write | `title`, `scope?`, `kind?` (task/pbi/bug/feature), `description?`, `parent?` (integer) | Add an item to MindWheel's own tracker: `id`. |
| `task.update` | write | `id` (integer), `scope?`, `state?`, `title?`, `description?` | Change an item in MindWheel's own tracker: `item`. |
| `note.discuss` | write | `id`, `spoken?` (boolean: the user talks out loud) | Talk a note through in its session: it summarises, asks the user to confirm and suggests where things belong. Returns `session`. |
| `note.sort` | write | `id` | Suggest where each part of a note belongs (facts, decisions, ideas, follow-ups…). Returns `session`. |
| `note.status` | write | `id`, `status` (open/filed) | Set a note's status. |
| `research.start` | write | `question`, `title?`, `work_item?` (integer), `entry?`, `scope?` | Start researching a question. |
| `research.continue` | write | `id` | Carry on with a research. |
| `research.finish` | write | `id` | Summarise a research so its takeaways can be filed. |
| `research.status` | write | `id`, `status` (open/review/done/parked) | Set a research's status. |

### References

| Action | Risk | Params | Does |
|---|---|---|---|
| `reference.save` | write | `title`, `url?`, `note?`, `kind?` (artifact/email/teams/web/document/file/note), `scope?` | Save a link or a note to References. |
| `reference.from_mail` | write | `look_for`, `kind?` (email/teams), `note?`, `scope?` | Find a mail or Teams chat and save it to References. |

### Reminders and Goals

| Action | Risk | Params | Does |
|---|---|---|---|
| `reminders.list` | read | `status?` (open/proposed/done/all), `scope?` (only that scope's: a reminder of no scope shows only without it, or with the Overview of a whole knowledge base) | The user's reminders. |
| `reminder.create` | write | `title`, `due?`, `note?`, `link?`, `scope?` | Add a reminder. |
| `reminder.update` | write | `id`, `status?` (open/proposed/done/dismissed), `due?` | Mark a reminder done, reopen, accept or dismiss it, or change its date. |
| `reminder.delete` | destructive | `id` | Delete a reminder. |
| `goals.list` | read |  | The user's goals and their latest progress. |
| `goal.create` | write | `title`, `horizon?`, `why?` | Add a goal. |
| `goal.status` | write | `id`, `status` (active/paused/achieved/dropped) | Set a goal's status. |
| `goal.progress` | write | `id`, `text` | Log progress on a goal. |
| `goal.coach` | write | `id`, `text` | Ask the goal coach something about a goal. |
| `goal.delete` | destructive | `id` | Delete a goal. |

### Today

| Action | Risk | Params | Does |
|---|---|---|---|
| `today.plan` | read | `day?` | The day's plan: what to do today, what to decide, and the side goal. |
| `today.check` | write | `item` (integer), `done` (boolean) | Tick an item of today's plan, or untick it. |
| `today.morning` | write |  | Run the morning routine: read mail and calendar and write today's plan. |
| `sync.calendar` | write |  | Sync the calendar into meetings now. Fails with a message when no calendar is connected. |
| `sync.email` | write |  | Read new mail for reminders now. |

### Meetings

| Action | Risk | Params | Does |
|---|---|---|---|
| `meetings.list` | read | `day?`, `scope?` | Meetings on a day, with their notes' status. |
| `calendar.upcoming` | read | `days?` (integer), `scope?` | Calendar meetings coming up, and the one running on the Mac. |
| `meeting.create` | write | `title`, `date`, `start?`, `attendees?` (list), `scope?` | Plan a meeting for later. |
| `meeting.prepare` | write | `meeting` | Prepare a meeting with the brain: questions and what to know, in its window on the Mac. |
| `meeting.mac.start` | write | `event?`, `title?`, `transcribe?` (boolean), `scope?` | Start a meeting on the Mac now: opens its window, takes notes and transcribes live. |
| `meeting.mac.note` | write | `text`, `meeting?` | Add a note to the meeting running on the Mac. |
| `meeting.mac.transcribe` | write | `on` (boolean), `meeting?` | Turn live transcription on or off in the meeting on the Mac. |
| `meeting.mac.stop` | destructive | `meeting?` | End the meeting on the Mac and write its summary and proposals. |
| `meeting.mac.file` | write | `meeting?` | File a reviewed meeting: its summary and the proposals left ticked. |
| `meeting.mac.status` | read | `meeting?` | The meeting open on the Mac: its stage, transcript and notes. |

### Backlog

| Action | Risk | Params | Does |
|---|---|---|---|
| `backlog.list` | read | `mine?` (boolean), `state?`, `scope?` | Work items (PBIs and bugs) from the tracker. |
| `workitem.get` | read | `id` (integer), `scope?` | One work item in full. |
| `workitem.search` | read | `query` | Find work items in the tracker, finished ones too. |
| `workitem.create` | external | `title`, `kind?` (pbi/bug), `description?`, `sprint?` (current/next/none), `scope?` | Create a work item in the tracker. |
| `workitem.update` | external | `id` (integer), `state?`, `assignee?`, `sprint?`, `comment?`, `scope?` | Change a work item's state, assignee or sprint, or add a comment. |
| `workitem.tasks` | external | `ids` (list), `state` (New/In Progress/Done) | Set the state of tasks under a work item. |
| `workitem.implement` | external | `id` (integer), `mode?` (ask/guided/fast), `strategy?`, `scope?` | Start implementing a work item in a Build session (it moves on the board as the user's rules say, else its session asks; see [Work items on the board](#work-items-on-the-board)). `ask`: the session reads the project's instructions, skills and commands first and asks the user how to start, with a choices block. Left out, the project decides: `ask` when its repository has ways of its own to start work (skills or commands but no `implement` skill, or instructions that start sessions of their own), else `guided`. Sessions it starts show under it, and it leads them. |
| `workitem.session` | write | `id` (integer), `scope?` | Open a Build session for a work item without a first message: the one already on it, else a new one. Data `session` (its id). |
| `workitem.tags.align` | external | `id` (integer), `scope?` | Write a work item's aligned MindWheel tags to the tracker. |
| `tracker.rules` | write | `set?` (a rule object; `action: column` with `column`), `remove?` (an id), `scope?` | The rules for moving work items on the board: `rules[]`, `events[]`, `projects[]`; see [Work items on the board](#work-items-on-the-board). |
| `backlog.proposed` | read | `scope?` | Backlog items proposed in the knowledge base, not yet in the tracker. |
| `backlog.propose` | write | `title`, `details?`, `bug?` (boolean), `source?`, `scope?` | Propose a PBI or bug in the knowledge base (not yet in the tracker). |
| `backlog.create` | external | `id`, `sprint?` (current/next/none), `parent?` (number or none), `related?` (strings), `not_duplicate?` (boolean) | Create a proposed backlog item in the tracker, linked to its parent (the entry's, else the one its text or source names) and as Related to its `related` items. Refused while it may duplicate an existing item, unless `not_duplicate` (which records it). |
| `backlog.duplicates` | read | `id?`, `scope?` | Check the proposals waiting to be created against the tracker, created entries and each other: `proposals[]` as in `kb backlog duplicates --json` (`verdict` likely/possible/none, `matches[]`), plus `notes[]`. |
| `backlog.link` | external | `ids` (strings), `parent?` (number or none), `related?` (strings), `scope?` | Set the parent and Related links of created items (backlog entry ids or work item numbers) in the tracker and the entries; several ids are linked to each other. |
| `backlog.drop` | external | `id`, `of`, `comment?` (boolean) | Drop a proposal as a duplicate of `of` (a work item number or entry id); `comment` adds its notes to that item first. |
| `backlog.reject` | destructive | `id` | Reject a proposed backlog item. |
| `work.startable` | read | `owner?` (me/meAndUnassigned/everyone), `types?` (list of pbi, bug, task), `scope?` | What can be started now: work in the current sprint nobody has started and no session works on. Left out, `owner` and `types` are the filter last used on the Mac for that scope. |

### Sprints

Sprint awareness works for Azure DevOps and MindWheel's own tracker. Jira and other trackers reached through Claude
show as `reachable: false`, `state: unknown`: MindWheel can't read their sprints, so these actions refuse them and the
Mac offers a Plan session that reviews the sprint with Claude's connector instead.

| Action | Risk | Params | Does |
|---|---|---|---|
| `sprint.status` | read | `scope?` | Each tracker's previous, current and next sprint; whether a new sprint started or the last one ended with none after it; and a sprint review waiting. Without `scope`, every tracker. |
| `sprint.review` | read | `owner?` (me/meAndUnassigned/everyone, default me), `scope?` | What the previous sprint (or the one whose review is waiting) left unfinished, each item with a suggested decision. |
| `sprint.apply` | external | `decisions?` (list of `id:action`), `accept_suggestions?` (boolean), `owner?`, `scope?` | Carry out decisions in the tracker. `action` is `done`, `resolved`, `move` (to the new sprint), `backlog`, `remove`, `keep` or `state:<name>`. With `accept_suggestions`, every other item `owner` shows gets its suggestion. Open tasks move with their item and are finished with it. Each item is applied on its own. |
| `sprint.create` | write | `name?`, `start?`, `finish?` (YYYY-MM-DD), `scope?` | Add the next sprint to MindWheel's own tracker: by default the same length as the last, starting the day after it ends (today if that has passed), its number one up. Azure DevOps answers with where to add it. |
| `sprint.dismiss` | write | `how` (not_now/done), `scope?` | Put the waiting review off until tomorrow, or mark it done. |

### Pull Requests

| Action | Risk | Params | Does |
|---|---|---|---|
| `prs.list` | read | `scope?` | The user's open pull requests: comments, approvals and what blocks completing. With `scope`, only those of the scopes it shows (Mac 2026-12-23 and later). |
| `prs.reviews` | read | `scope?` | Pull requests waiting for the user's review: `reviews[]{id, title, repo, url, author, draft, required, project, session?}` (`session`: the review session, once started). With `scope`, only those whose `project` it shows (Mac 2026-12-23 and later). |
| `pr.review` | write | `id` | Start a session that reviews the pull request, or return the one that does: `session`. It asks the user before posting any comment or vote. |
| `pr.get` | read | `id` (integer) | One pull request with its comment threads. |
| `pr.comment` | external | `id` (integer), `text` | Post a new comment on a pull request. |
| `pr.reply` | external | `id` (integer), `thread` (integer), `text`, `resolve?` (boolean) | Reply on a comment thread, and resolve it if asked. |
| `pr.thread` | external | `id` (integer), `thread` (integer), `status` (fixed/wontFix/closed/active) | Set a comment thread's status. |
| `pr.approve` | external | `id` (integer) | Approve a pull request. |
| `pr.vote` | external | `id` (integer), `vote` (approve/approve-with-suggestions/wait-for-author/reject/reset) | Vote on a pull request. |
| `pr.complete` | external | `id` (integer), `auto?` (boolean), `strategy?` (squash/noFastForward/rebase/rebaseMerge), `delete_branch?` (boolean), `complete_work_items?` (boolean), `message?` | Complete (merge) a pull request now, or set it to complete by itself when ready. |
| `pr.autocomplete.cancel` | external | `id` (integer) | Cancel a pull request's auto-complete. |
| `pr.comments.handle` | write | `id` (integer), `mode?` (withMe/simpleOnly/all) | Have a session work through a pull request's comments. |
| `pr.conflicts` | write | `id` (integer) | Have a session resolve a pull request's merge conflicts. |
| `pr.build.fix` | write | `id` (integer) | Have a session fix a pull request's failed build. |
| `pr.build.rerun` | external | `id` (integer) | Run a pull request's build again. |

### Factories

| Action | Risk | Params | Does |
|---|---|---|---|
| `factories.status` | read |  | Each software factory: running, paused or stopped, what it works on, progress and open questions. |
| `factory.get` | read | `factory` | A factory's whole configuration and state. |
| `factory.board` | read | `factory`, `refresh?` (boolean) | A factory's board: each work item's lane (Up next, Working, Needs you, In review, Done), why one needs the user, and whether its code is in main yet or waits in a pull request or on a branch. |
| `factory.create` | write | `name`, `scopes?` (list), `assigned_to_me?` (boolean), `unassigned?` (boolean), `pbis?` (boolean), `bugs?` (boolean), `sprint?` (current/currentAndNext/any), `resume_started?` (boolean), `new_work_items?` (never/propose/create), `questions?` (whenUnsure/checkpointsOnly/never), `strategy?`, `checkpoints?` (list), `open_prs?` (boolean), `complete_prs?` (boolean), `merge_to_main?` (boolean), `max_parallel?` (integer), `hours?` (number), `until?` | Make a new software factory. It doesn't start until asked. |
| `factory.update` | write | `factory`, `name?`, `scopes?` (list), `assigned_to_me?` (boolean), `unassigned?` (boolean), `pbis?` (boolean), `bugs?` (boolean), `sprint?` (current/currentAndNext/any), `resume_started?` (boolean), `new_work_items?` (never/propose/create), `questions?` (whenUnsure/checkpointsOnly/never), `strategy?`, `checkpoints?` (list), `open_prs?` (boolean), `complete_prs?` (boolean), `merge_to_main?` (boolean), `max_parallel?` (integer), `hours?` (number), `until?` | Change any of a factory's settings or its name. |
| `factory.duplicate` | write | `factory`, `name?` | Copy a factory with its settings. |
| `factory.delete` | destructive | `factory` | Delete a factory (stopping it first if it runs). |
| `factory.start` | write | `factory` | Start (or start again) a software factory. |
| `factory.pause` | write | `factory` | Pause a factory: it takes no new work items, and its sessions stop where they are. |
| `factory.resume` | write | `factory` | Resume a paused factory: its sessions carry on where they stopped. |
| `factory.stop` | destructive | `factory` | Stop a factory: it starts nothing new and its sessions finish the step they're on. |
| `factory.settings` | write | `factory`, `max_parallel?` (integer), `questions?` (whenUnsure/checkpointsOnly/never), `hours?` (number) | Change how a factory runs. |
| `factory.answer` | write | `question?`, `answer`, `factory?`, `work_item?` (integer) | Answer a question a factory asked, or what a card's session asks (factory and work_item instead of question), such as whether to move its work item on the board. |
| `factory.question.skip` | write | `question` | Let the factory decide a question itself. |
| `factory.item.skip` | write | `factory`, `work_item` (integer) | Skip a work item for this run of a factory. |
| `factory.item.done` | write | `factory`, `work_item` (integer) | Move a factory's work item to Done by hand, from In review or Needs you: when its code is merged already or nothing more is needed. Its open questions close and its session is told to close the work out. Data `text`. Mac 2026-12-17 and later. |
| `factory.item.requeue` | destructive | `factory`, `work_items?` (list), `all?` (boolean), `note?`, `keep_work?` (boolean) | Put a factory's work items back in Up next to start again (reset or restart them), from Working, Needs you, In review or Done. Their sessions stop and are archived, their open questions go, the tracker shows them as New, and the next session starts with the note. Branches and pull requests stay; the reply names the open ones. |

### Strategies

| Action | Risk | Params | Does |
|---|---|---|---|
| `strategies.list` | read |  | The strategies a Build session or factory can follow. |
| `strategy.get` | read | `slug` | One strategy in full. |
| `strategy.save` | write | `slug?`, `title`, `summary?`, `instructions`, `model?` | Write a strategy of the user's own, or change one. |
| `strategy.delete` | destructive | `slug` | Delete a strategy of the user's own (a changed built-in goes back to the original). |
| `strategy.draft` | write |  | Draft a new strategy together with the brain in a session. |

### Sessions

| Action | Risk | Params | Does |
|---|---|---|---|
| `sessions.list` | read | `scope?` | Plan and Build sessions, and which ones wait for the user. With `scope`, only those it shows (Mac 2026-12-23 and later). |
| `session.read` | read | `id`, `last?` (integer) | The latest messages of a session. |
| `session.start` | write | `space` (plan/build), `message`, `title?`, `strategy?`, `scope?` | Start a Plan or Build session with a first message; for deeper work like planning or implementing. |
| `session.lead` | write | `brief`, `title?`, `strategy?`, `helpers?` (integer), `scope?` | Start a Build lead session that splits the work over helper sessions. |
| `session.send` | write | `id`, `text` | Send a message to a session. |
| `session.stop` | destructive | `id` | Stop what a session is doing. |
| `session.retry` | write | `id` | Send a session's last message again after it failed; for a session with `connectionLost`, carry on now. |
| `session.allow` | write | `id` | Allow what a session was refused, for that session. |
| `session.allow_always` | write | `id` | Allow it for that session and every session from now on. |
| `tools.always_allowed` | write | `set?` | The always-allowed tools (`tools[]`); `set` replaces them. |
| `session.dismiss_denials` | write | `id` | Leave what a session was refused as it is: it no longer waits on the user. |
| `session.tracker` | write | `id`, `column?` or `state?` or `leave?` (true), `remember?` (once/always), `tag?`, `dismiss?` (true) | Answer a session's `trackerAsk`: move its work item to a board `column` (the state follows the column's mapping) or to `state`, or leave it; `always` saves a rule (with `tag`: only for items with that tag). `dismiss: true` closes the ask without moving anything or saving a rule. |
| `session.folder` | write | `id`, `add?`, `include_in?`, `never?` | Answer a session's `foreignFolder` offer (it works in a repository that isn't a project). `add` true adds it as a project of its own in the group of `include_in` (else the session's scope's); `include_in` (the selected scope) also shows it there when that is a scope of its own; `never` true never offers that folder again; `add` false alone is Not Now. |
| `outside.list` | read | `scope?` (only those of the scopes it shows; Mac 2026-12-23 and later) | `sessions[]{id, title, origin (terminal/desktop/other), originTitle, scope, cwd, updated, activeNow, ignored}`, `sources[]` (the origins turned on in the Mac's Settings): Claude Code sessions started outside MindWheel in the projects' folders in the last two weeks. List the ones not `ignored` with their scope's sessions ("Started in Terminal"), the ignored ones under an "Ignored · n" section with Show Again. |
| `outside.get` | read | `id` | `session` (as in `outside.list`), `items[]{role (user/assistant/tool), text, at?}` (the last 200): what was said in it, to read before carrying it on. |
| `outside.continue` | write | `id`, `carry?` (together/takeOver, default together), `message?` | Carry one on in MindWheel. `together`: the same session, shared; what is said in the terminal or Claude desktop keeps showing in it (user lines with `from` set to where they came from). `takeOver`: MindWheel goes on with a copy; the original stays as it was. Returns `session` (the new session's id); `message` is sent to it at once (a reply box under an outside session's transcript sends with `together`). |
| `outside.source` | write | `origin` (terminal/desktop/other), `shown?` (false hides them) | Which places' sessions show (the desktop apps' Settings; on by default for terminal and desktop). |
| `outside.ignore` | write | `id`, `ignored?` (false shows it again) | Ignore an outside session, or bring it back. |
| `session.strategy` | write | `id`, `strategy` | Give a session a strategy, or take it away. |
| `session.to_build` | write | `id` | Move a Plan session to Build. |
| `session.archive` | write | `id`, `archived?` (boolean) | Archive a session, or take it out of the archive. |
| `session.delete` | destructive | `id` | Delete a session (stopping it first). |

### Testing

| Action | Risk | Params | Does |
|---|---|---|---|
| `test.status` | read | `scope?` | Testing set-up and the latest test delivery for a project. |
| `test.detect` | write | `scope?` | Look for what can be tested in a project again (apps, web, services); data `targets[]{id, type, title}`. A project-wide scope covers its scopes' repositories. |
| `test.check` | write | `scope?` | Check this Mac's tools and the project's compatibility for testing again. |
| `test.deliver` | write | `target`, `scope?` (the target's `scope` from `test.status`; a bigger scope that shows it works too), `session?` (the Build session whose version to build, from `test.sources`; absent: the latest main, or the Mac's own copy, as `test.sources` `local` says) | Build a test target and deliver it: to the phone, a preview, a link. A Build session's "Test" button, and the Test screen's "Build" for a target that is `ready` with no `unavailable`. The answer comes when the build is done, often minutes later: wait up to 45 minutes. Meanwhile `test.status` lists the delivery with `state: building` |
| `test.fix` | write | `delivery?` (default: the project's latest build, when it went wrong), `scope?`, `text?`, `new?` (boolean) | Have a session fix a test build that failed or wouldn't install; when it's done, the build is made and delivered again. Data `session, title, continued` |
| `test.server.stop` | destructive | `id` | Stop a running dev server. |
| `test.stop` | destructive | `target`, `scope?` | Stop the build of a target that is running; the delivery ends as `failed`, "You stopped it". |
| `test.repair` | write | `scope?` | Fix testing when it misbehaves: stop builds that hang and Gradle's background processes, stop dev servers, read the Mac's shell settings again and look at its tools again. Says what it did. |

### Projects

| Action | Risk | Params | Does |
|---|---|---|---|
| `scans.list` | read |  | Project scans and what they found. |
| `scan.start` | write | `scopes?` (list), `kinds?` (list), `sources?` (list), `focus?` | Scan projects for facts, decisions, architecture and more. |
| `scan.stop` | destructive | `id` | Stop a scan. |
| `scan.apply` | write | `id`, `findings?` (list) | Add a scan's findings to the knowledge base. |
| `repos.pull` | write | `scope?` | Pull the latest of a project's repositories (fast-forward only). |
| `people.list` | read | `query?` | People MindWheel knows: names, emails. |
| `people.refresh` | write |  | Read the people directory again. |

### Settings

| Action | Risk | Params | Does |
|---|---|---|---|
| `settings.get` | read |  | MindWheel's settings: the AI brain and models, voice, meetings, calendar and general ones. |
| `settings.ai` | write | `task` (brain/work/ask/meetings/voice/background/calendar), `model?`, `provider?` | Choose the brain or the model for a task. |
| `settings.voice` | write | `engine?` (keyless/api), `rate?` (number), `language?` (auto/da-DK/en-US), `barge_in?` (boolean) | Change voice settings. |
| `settings.meetings` | write | `language?`, `microphone?` (boolean), `computer_audio?` (boolean) | Change how meetings are transcribed. |
| `settings.general` | write | `appearance?` (system/light/dark), `open_in?` (""/plan/build), `morning?` (boolean), `calendar_minutes?` (integer) | Change general settings. |
| `notifications.rules` | write | `set?` (an object of the fields to change), `test?` (boolean) | When MindWheel shows notifications: kinds, only while it isn't in front, the per-session limit, quiet hours and muted projects; see [Notifications](#notifications). |
| `app.mode` | write | `mode` (plan/build) | Switch the Mac app to Plan or Build. |
| `app.update.check` | read |  | Look for a newer MindWheel on the release feed now; see [Updating MindWheel from the phone](#updating-mindwheel-from-the-phone). |
| `app.update.install` | destructive | `version` | Update MindWheel to the newest version, then restart it. |

### Data the screens need

Lists of entries use the entry summary of `entries.list` (`id, section, scope, title, date, summary, tags[], fields{}`).

| Action | `data` |
|---|---|
| `overview` | `scope, proposedFacts, followupsMine, followupsWaiting, workItems, factoriesRunning, factoryQuestions, sessionsWaiting[]` (sessions as in `sessions.list`) |
| `entries.list`, `knowledge.search`, `facts.*`, `followups.list`, `meetings.list`, `backlog.proposed`, `fact.links` | `entries[]` |
| `entry.read` | `id, title, body` |
| `entry.create`, `reference.save` | `id` |
| `reminders.list` | `reminders[]`: `id, title, due, status (open/proposed/done/dismissed), note, scope?, link?` |
| `goals.list` | `goals[]`: `id, title, horizon, status (active/paused/achieved/dropped), lastProgress?, openSuggestions` |
| `today.plan` | `day, today[], toDecide[], sideGoal[]`, each `{item, text, done, notRelevant, scope?, ref?}`; tick with `today.check` `item` |
| `quiz.round` | `questions[]`: `fact, question, answer` (show the question, reveal the answer, then `quiz.answer`) |
| `backlog.list`, `workitem.search` | `items[]` as in `tracker.items` |
| `work.startable` | `owner`, `items[]`: `id, kind (pbi/bug/task), title, state, assignee, mine, scope, sprint, parent?` (a task's PBI or bug); start one with `workitem.implement` |
| `sprint.status` | `trackers[]`: `key, kind, scopes[], reachable, state (running/between/ended/upcoming/none/off/unknown), current?, previous?, next?` (each `{name, path, start, finish}`), `days_since_end?, can_create, create_url, note`; `reviews[]`: `key, sprint, target?` |
| `sprint.review` | `key, sprint, target?, backlog` (where "no sprint" is), `items[]` as in `tracker.items` plus `suggestion{decision, reason, code}` (`code` is the `sprint.apply` action) |
| `sprint.apply` | `results[]`: `id, ok, message` |
| `sprint.create` | `name, path, start, finish` |
| `prs.list` | `prs[]`: `id, title, repo, repo_id, scope, url, draft, author, source, target, created, merge_status, auto_complete, reviewers[]{name, vote, required, vote_name}, work_items[], open_threads, threads_total, others_comments?[]{author, date, thread}, policies[], blockers[], strategies[], keep_branch` (snake case, as `kb pr list --json`; ready to complete when `blockers` is empty) |
| `pr.get` | the same for one, plus `description` and `threads[]{id, status (active/pending/fixed/wontFix/closed/byDesign), file, line, published, comments[]{id, author, content, date}}` (`file` empty: a general comment) |
| `factories.status` | `factories[]`: `id, name, scopes[]` (scope ids it works in), `status (never/running/paused/windingDown/stopped), progress?, maxParallel, questionsMode, tasks[]{workItem, title, session, milestone?}, questions[]{id, text, options[], workItem?, knowledge?}, lanes{working, needsYou, review, done}` (how many items are in each lane; `knowledge: true` marks a question only about filing something in the knowledge base, Mac 2026-12-23 and later: it is listed with the other questions to answer but its item stays in its lane, never Needs you), `mainText?` (what's in the default branch, as `factory.board`'s `main.text`, once the board has been loaded) | With `params.scope` (Mac 2026-12-08 and later), only the factories working in that scope or in one it includes: pass the selected project so only its factories show. `windingDown` ("Finishing up": no new work, sessions finish their step) offers Keep Running (`factory.start`: the run goes on) and Stop Now (`factory.stop`: while finishing up it stops at once, sessions where they are)
| `factory.board` | see [Factory board](#factory-board) |
| `factory.get` | one of those plus `rules{}` (as in the factory editor) and `problems[]` |
| `factory.create`, `factory.duplicate` | `id` (`factory.create` also `problems[]`: it is made even when it can't start yet) |
| `strategies.list` | `strategies[]`: `slug, title, summary, origin (builtIn/custom/override), model, sessions, spawns`; `strategy.get` adds `instructions` |
| `sessions.list` | `sessions[]` as the `sessions.list` method |
| `session.read` | `items[]`: `role, text, at?` |
| `scans.list` | `scans[]`: `id, scope, kinds[], running, failed, note, findings[]{id, kind, title, summary, status}` |
| `people.list` | `people[]`: `name, email` |
| `settings.get` | `ai{brain, tasks{<task>: {title, provider, model}}, providers[]{id, name, models[]}}`, `voice{engine, provider?, rate, language, bargeIn, confirmsRisky}`, `meetings{language, languages[]{id, name}, microphone, computerAudio}`, `general{appearance, openIn, morning, calendarMinutes}`, `remote{enabled, port, phones[]}` |
| `test.status`, `test.check` | as the `test.status` method |
| `test.detect` | `targets[]`: `id, type, title` |
| `fact.links.suggest` | `suggestions[]`: `id, why, title` (link one with `fact.link`); answered once the brain has looked. The Mac answers at once and shows them beside the fact |
| `followups.duplicates` | `proposed` (how many merges it proposed; they wait under Follow-ups, `followup.merge` keeps one) |
| `entry.ask`, `meeting.prepare`, `research.start` | `session` (the Plan session it started; `research.start` also `id`, the research entry). On the Mac `entry.ask` opens the Ask window and `meeting.prepare` the meeting window instead |
| `entry.move` | `id` (the entry's new id) |
| `backlog.propose` | `id` (the proposal) |
| `backlog.create` | `id, url` of the work item (the Mac answers before it is created) |
| `calendar.upcoming` | as under Meetings on the Mac; `open` is always false where no meeting window exists |

Tasks for `settings.ai`: `work`, `ask`, `meetings`, `voice`, `background`, `calendar`, or `brain` (then `provider`).
An empty `model` goes back to the default. Turning confirmations off is only possible on the Mac (Settings → Voice).

### Meetings on the Mac

The Mac runs the meeting itself (its microphone and computer audio, live transcription, the meeting window), as when
the user presses Start and Transcribe in the meeting window. For a meeting heard by the phone, use the `meeting.*`
methods above instead.

| Action | `data` |
|---|---|
| `calendar.upcoming` | `events[]`: `{id, title, scope, date, start, end, attendees[], online?, status (scheduled/prepared/live/review/filed/cancelled), open}` sorted by date and start (`open`: its window is open on the Mac); `next` (the id of the one running, else the next to start; may be null) |
| `meeting.mac.start` | `meeting, title, transcribing` |
| `meeting.mac.note`, `meeting.mac.stop`, `meeting.mac.file` | `meeting` (`stop` also `stage`) |
| `meeting.mac.transcribe` | `transcribing` |
| `meeting.mac.status` | `meeting, title, stage (prepare/live/summarizing/review/filed), transcribing, lines, notes, started?, transcript[]{time, speaker, text}` (the last 40 lines), `proposals[]` (entries, in `review`); `{}` when no meeting is open |
| `meeting.create` | `meeting` |

`meeting.mac.start` without `event` starts a new meeting now ("Quick chat 14:05" unless `title` is given); with
`event` it starts that calendar meeting. It transcribes unless `transcribe` is false; when the user hasn't turned the
Mac's reminder off, `speech` ends with "Tell everyone it's being transcribed." `meeting?` left out in the others means
the meeting running on the Mac (the most recent when several are open). After `meeting.mac.stop` the stage is
`summarizing` and then `review`: show `meeting.mac.status` `proposals`, then `meeting.mac.file` files the summary and
the proposals (all are kept; untick them on the Mac to leave some out). To review each suggestion from the phone, open
the meeting with `meeting.get` and use `meeting.review.*` and `meeting.file`. The `meeting.changed` event fires for these
too. Past meetings: `meetings.list` (a day), `entry.read`, and the `meeting.get` method.

### Navigation

`app.show` `screen` is one of: `today`, `timeline`, `project`, `sessions`, `reminders`, `goals` (`id?`: a goal to select), `prs`, `overview`,
`decisions`, `meetings`, `facts`, `architecture`, `followups`, `backlog`, `discussions`, `ideas`, `research`,
`references`, `inbox`, `build`, `factory` (`id`: a factory id or name), `session` (`id`), `test` (`id`: a scope),
`strategies` (`id`: a slug to select), `settings` (`id`: `general`, `appearance`, `knowledgeBase`, `ai`, `meetings`,
`sources`, `connections`, `voice`, `remote`, `shortcuts`, `about`), `entry` (`id`: an entry id), `meeting` (`id`: opens
its window), `ask` (`id?`: the scope to ask in), `assistant`. It brings MindWheel on the Mac to the front there: for "show me the backlog" said to
the Mac, or a "Show on Mac" button on the phone.
