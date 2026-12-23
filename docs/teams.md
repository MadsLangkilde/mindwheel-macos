# Teams: members, roles, factory permissions and approvals

MindWheel in a team: one or more MindWheels (each a Mac or a Windows PC that runs the engine), each with its own
owner, members, factories and rules. This is the design; the protocol is in `remote-api.md` ("Members and roles",
"Task requests").

## Who is who

- **Identity** is a person key (`PersonKey`): a P-256 key pair each person's MindWheel makes once, with a name and an
  email they set. No outside account. The same key is the same person on every MindWheel.
- **The owner** is the person whose computer runs the MindWheel. Their paired phones, their desktop shell and their
  own MindWheels on other computers (marked "It's me", `status: owner`) are the owner. The owner can do everything and
  is never asked for approval.
- **Members** are the people the owner let in (`network-people.json`): allowed at a join request, by an invite, or
  by a project's team list. Blocked people are not members.

## Roles on a MindWheel

Each member has one role on this MindWheel, set by the owner (Settings → Network → People, or `network.person`
`role`). New members are Members.

| Role | What it means |
|---|---|
| Admin | Approves and declines other people's task requests on the factories shared with them, and answers, starts and stops those factories. Doesn't manage members or sharing. |
| Member | Does what each factory's sharing allows (the existing per-factory permissions: see, view, answer, control, edit, couple). |
| Viewer | Only looks: keeps `see` and `view` whatever a factory's sharing says; never adds tasks unless a factory names them. |

A role caps or lifts what a factory's sharing gives (`TeamAccess.capped`); it never shows a factory the sharing
doesn't: a private factory stays for the people it names, admins included.

## Adding tasks to a factory

Each factory says, per role, how tasks may be added to it (`sharing.adding`), with exceptions per person:

| | Default |
|---|---|
| Admin | Add directly |
| Member | Needs approval |
| Viewer | Can't add |

The three ways are `direct` (the tasks go in at once), `approval` (they wait as a request) and `never`. A person's
own exception wins over their role. The owner always adds directly. Someone who can't see the factory can't add to
it (it looks like no factory at all), and someone who came in without asking (joining set to "Anyone", on no team
list) adds nothing unless the factory names them in an exception.

"Adding" is both making new tasks in the factory (`work.create` with `factory`) and queueing work items already in
the tracker (`factory.queue`, which also needs `control` as before). Taking items out of the queue only needs
`control`.

## A request that needs approval

1. A member adds tasks; the engine finds `approval` and keeps a **task request** instead (`task-requests.json`):
   who (from the connection's proven key, never from the request's params), their role and device, the titles or
   work items, kind, scope (one of the factory's), whether to start the factory, and when.
2. The requester gets `status: pending` with the request and a line to show ("Sent to Mads for approval: 2 tasks
   for API"). Their factory card shows "2 waiting for approval"; `factory.requests` lists their requests with
   status pending / approved / declined / withdrawn / failed, and the approver's note.
3. Approvers are the owner (Mac, paired phones, own MindWheels) and admins who can see the factory. Nobody approves
   their own request. They see it in Needs you: "Anna wants to add 2 tasks to API", the titles, Anna's role and
   device, Approve and Decline with an optional note. The owner's phones get a push.
4. Approve makes the work items (assigned to the owner, in the request's scope, in the current sprint) and queues
   them in the factory, then starts it if the request asked and the requester could start it. Decline only
   records it. Either way every connection that may see the request gets `factory.requests.changed`.
5. The requester can withdraw a pending request. Blocking or forgetting someone declines what they have waiting.

Limits: 20 tasks per request, 10 pending requests per person, 100 pending in all; the latest 200 decided ones are
kept.

## Audit trail

Each request keeps who asked, from which device, with which role, what, when, who decided, when, and the note. The
factory's history gets a line for every step ("Anna asked to add 2 tasks; it waits for approval", "Mads approved
Anna's #41, #42"), as it already does for what guests do.

## Several MindWheels

Each MindWheel enforces its own members, roles, factory rules and requests, on its own engine; nothing is shared
between them but the person's key. Anna can be an Admin on the team's build server and a Viewer on Bo's Mac. A
request lives on the MindWheel that runs the factory, and only that MindWheel's owner or admins decide it; the
requester's MindWheel or phone only shows it. Clients show the role per MindWheel ("Runs on Build server · you're
a Member").

## Older clients

- The owner's own phones and shells are the owner: they add directly, as before, and see requests only when they
  know `approvals` (in `hello` `features`).
- An older guest MindWheel that queues work items gets a done answer whose line says it was sent for approval, so
  nothing it shows is wrong. Guests could not call `work.create` before; now they can, with `factory`.
- Data from before roles: every member is a Member, every factory has the default adding rule, which is the same
  as before for queueing only where the person had `control` and now asks for approval. An owner who wants the old
  behaviour sets Members to "Add directly" on that factory.

## Later

- Admins managing members, and roles per project or team list (`team` audiences) rather than per person.
- Approvals on the requester's own Mac and phone for admins of someone else's MindWheel (the engine already allows
  it: `factory.requests` and `factory.request.decide` from a guest admin).
- Requests for other changes (settings, starting a factory) through the same flow.
- Windows UI for roles and approvals (the engine already enforces them there).
