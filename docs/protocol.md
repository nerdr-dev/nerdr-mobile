# The app's protocol

Draft, version 0. What the app and the connector say to each other.

The protocol does not depend on how the two are connected. Today the app
runs `ssh HOST nerdr-mobile serve` and the protocol goes over its
standard input and output. Later the same lines go through the relay.
The app never speaks [nerdr's API](https://nerdr.app/api/overview/)
itself: the connector does, so the connector can add what the API lacks,
and enforce who may do what.

## Lines

JSON, one object per line, each way, at most 4 MB a line. Ignore fields
and events you do not know.

The connector speaks first, with the welcome:

```json
{"protocol":0,"connector":"v0.1.0","folders":["/home/you/develop"]}
```

`folders` are the folders the connector serves so far; each has a nerdr
of its own. Started with no folder named, the connector serves every
folder nerdr runs in on the machine: those nerdr says within five
seconds of the app connecting are in the welcome, and the rest, and new
ones, arrive later with a `folder` event.

The app connects to several connectors at once, one on each of its
servers. IDs mean something on their own connector only, and a folder
of the same path on two of them is two folders.

## Other machines

Started with `--servers FOLDER`, the connector also follows the machines
in `[[servers]]` of nerdr's config on its machine, through
[`nerdr api --servers FOLDER`](https://nerdr.app/api/servers/): nerdr
must run in `FOLDER` there, and each server take the machine's SSH key
without a password. Each such machine is one nerdr more, in the folder
`[[servers]]` names, and is named by its `machine`, the server's name in
the config; its `folder` is said for showing, and is `""` until it was
first reached. A folder of the connector's own machine has no `machine`
(`"local"` is taken as none).

So a nerdr is named by `machine` when there is one, and by `folder` when
not: in requests, in answers to `folders`, and in events. `ports`,
`stopped`, `start`, `new_repo`, `publish_repo`, `publish_where` and `upload` are for the connector's own machine only, and the
app cannot forward a port to another.

## Requests

```json
{"id":1,"op":"state","folder":"/home/you/develop"}
```

- `id` is any JSON value, sent back with the answer.
- `folder` says which nerdr the request is for. It can be left out when
  the connector serves one folder, but not for `start`. `machine` says it is one of the
  [other machines](#other-machines); its `folder` is then not needed.
- The answer is `{"id":…,"result":…}` or `{"id":…,"error":"…"}`; the
  error is a sentence for people.
- Requests are answered in the order they were sent. Events can come in
  between.

| `op` | Does |
|---|---|
| `folders` | The folders, and whether nerdr is reached in each: `[{"folder":…,"running":true,"nerdr":"v0.9.0","key":"…"}]`, or `"running":false` with `error`; then the other machines, each with `machine`. `key` is what [notifications](#what-a-notification-carries) name it by |
| `ports` | The TCP ports programs of the user's listen on, on loopback or every address, for a preview: `[{"port":5173,"host":"127.0.0.1","pid":4242,"process":"node","command":"node …/vite","dir":"/home/you/develop/fix-login/web","http":true}]`. `host` is where to reach it from the machine; `dir` the program's working directory, to match with a tab's; `http` whether it answered an HTTP request. Linux and macOS |
| `stopped` | The folders with saved tabs where nerdr does not run, so it can be started there: `[{"folder":…,"tabs":3,"saved":"2026-11-22T22:52:11+01:00"}]`. With folders named to the connector, only those |
| `start` | Starts nerdr in `folder`, which restores its saved tabs and starts their agents. Answered once nerdr runs, or with why it could not be started; a `folder` event follows when it is reached. With folders named to the connector, only in those. It can take some seconds, and requests sent meanwhile wait |
| `new_repo` | Makes a repository right under `folder`, where nerdr runs and is reached, for a tab to be made in: `name`, and `description` for its README. A git repository on `main` with the README as its first commit; with `github` `"private"` or `"public"`, also one on GitHub, made with `gh` on the machine as `origin`, and pushed to. `{"name":…,"path":…,"url":…}`, `url` the GitHub one; the push is tried again for some seconds while GitHub refuses it for a repository so new. When GitHub has none, or it could not be pushed to (`url` is there then), `github_error` says why, and the repository on the machine is made all the same. When GitHub refuses the first commit for an email address the user keeps private (GH007), it is made again with their noreply address, which the repository's own config is set to, and `email` says it, whether or not the push then went well, or `email_error` why only the commit has it; when that cannot be done, as when `main` has moved on by then, `github_error_code` is `private_email`, and to push again is of no use. nerdr's `repos` lists it from then on. It can take some seconds, and requests sent meanwhile wait |
| `publish_repo` | Pushes a repository nerdr knows in `folder`, named as `repos` names it in `repo`, to GitHub: `branch`, a tab's (left out, only the base is pushed), and first its base, as nerdr finds it (the branch it was stacked on, else origin's default, `main` or `master`; never what the main checkout is on). One with no `origin` is first made on GitHub with `gh`, as `github` says, `"private"` or `"public"`, with `description`; an `origin` must be one repository on github.com, every URL of it. With `pr` true, a pull request of `branch` is opened, unless one is open. `{"url":…,"made":true,"pushed":["main","start"],"pr":…,"pr_was_open":false,"uncommitted":2}`: `url` without credentials; `uncommitted` how many files in the branch's worktree have changes not committed, and so not pushed, or `uncommitted_error` why that could not be told; `local_error` what of the push could not be noted in the repository (origin's tracking refs, the branches' upstream, set as `git push -u` would). git runs as nerdr's gitsafe runs it: its folders pinned from the main checkout, no hooks or fsmonitor; a repository whose own config names a program to run is refused. The push reads none of the repository's config: the commits are named once and pushed, all or none (`--atomic`), over ssh or https, to the URL of the repository origin names, from a repository of the connector's own that borrows the objects. Requests sent meanwhile wait |
| `publish_where` | Where `publish_repo` would push the repository `repo` of `folder`: `{"repo":"you/shop","url":"https://github.com/you/shop","base":"main"}`, the repository on GitHub its `origin` names, without `repo` and `url` when it has no `origin` and would first be made; `base` is the branch pushed when no `branch` is given. For the app to show before it asks for the push: the repository's config says it, and an agent can write that. The app then sends `repo`'s value, or `""`, as `to` with `publish_repo`, which is refused when `origin` names another by then; and, when it pushes the base alone, that branch as `base`, refused when the base is another |
| `upload` | Keeps a file the app sends, as a photo, on the machine, for an agent to read: the app puts its path in what it says to the agent. Sent in parts, each `data` in base64 (`""` for none), at most 1 MB before it, so a line stays well under 4 MB: the first with `name`, the rest with `upload`, which each answer says, `{"upload":"…"}`; the last with `last` true, answered `{"upload":"…","path":"/home/you/.cache/nerdr-mobile/uploads/20261201-101500-1a2b3c4d/photo.jpg"}`. A part that is refused ends its file. The name is made plain to type, each file is in a folder of its own under one readable by the user only, which is refused if it is a link or another's; a file is 50 MB at most. A connection has at most 4 files begun and not ended: one more drops the one begun first. Those not written to for a week are removed when another comes, and the parts of a file not yet whole when the connection ends |
| `push_register`, `push_set`, `push_unregister`, `push_devices` | The devices that are notified; see [Notifications](#notifications) |
| anything else | Passed to nerdr's API in `folder`, with the other fields as its parameters, and answered with nerdr's answer: `state`, `read`, `send`, `type`, `answer`, `seen`, `wake`, `repos`, `new_tab`, `new_terminal`, `new_agent`, `review`, `close_tab`, `close_pane`, `spinoff_create`, `spinoff_skip`, `view`, `unview`, `scroll`, `quit` |

`subscribe` is refused: the connector subscribes to every folder itself.

`view` says how big the app's screen of a pane is, `{"target":…,"cols":C,"rows":R}`,
so that its program draws for that size while the app is the one that
used the pane last, the TUI and other apps being others. Each app has a
connector, and with it a connection to nerdr, of its own, so nerdr tells
them apart. The app sends it when it shows a pane and when the size
changes, and again every 20 seconds while it shows it: a claim not
renewed lapses, as one of a phone that went to sleep must. `unview`
`{"target":…}` lets go of it, when the app leaves the pane or goes to
the background. A nerdr without them answers `no op "view"`, and the app
shows the pane in the size it has.

`read` says, besides `text`, `alt` when the program is on the alternate
screen, where it keeps its history itself and nerdr has none to send,
and `wheel` when it also takes the mouse wheel. Then a swipe past the top
or the bottom of the text scrolls the program's own view: `scroll`
`{"target":…,"lines":N}` sends it N steps of the wheel, up (to older
text) when positive, down when negative, as nerdr's window does when
its wheel turns over the pane, and counts as using the pane, as `type`
does. Never arrow keys: in an agent they walk through what was asked
before. A program no longer to be scrolled so is refused (`does not
scroll`), a nerdr without it answers `no op "scroll"`, and one that
does not say `alt` and `wheel` is never asked.

A preview is not in the protocol: the app opens the port itself, as
`ssh -L` does, over the SSH connection the protocol goes over, and
shows it in a WebView. Through the relay there will be no such thing.

`quit` stops the folder's nerdr and its agents, so the app should ask
before it sends it. A `folder` event then says nerdr is no longer
reached there, until it is started again: with `start`, or on the
machine.

The connector starts nerdr as `nerdr connect` does from another machine:
it runs `nerdr bridge FOLDER`, which starts nerdr's core when none runs,
with the environment of the user's login shell and, where logind would
end it with the SSH session, in a scope of its own. With no client to pass
on, the bridge then ends, and the core works on.

What nerdr's requests take and answer, and what its events carry, is in
[nerdr's API](https://nerdr.app/api/requests/), also as
[JSON Schema](https://nerdr.app/api/schema/) to generate the app's types
from (`nerdr api --schema`).

## Events

Lines with an `event` field and no `id`.

| `event` | Fields | When |
|---|---|---|
| `folder` | `folder`, `machine`, `running`, `nerdr`, `error`, `key`, `gone` | nerdr in a folder, or on another machine, was reached, or no longer is, or a folder was found. The connector keeps trying. With `gone` true, a machine left `[[servers]]` and is followed no longer: forget it |
| nerdr's own | as in nerdr's API, plus `folder`, and `machine` for another machine | `agent`, `waiting`, `tab_opened`, `tab_closed`, `tab`, `question`, `answered`, `spinoff`, `notice`, `lost` |

A tab whose agent asked to have parts of its work split off into new
tabs has `spinoff` in `state`, and a `spinoff` event when that changes
(null when it is gone through). The app answers each part, the first
first, with nerdr's `spinoff_create` or `spinoff_skip`, which the
connector passes on as it does every op of nerdr's.

To follow along: wait for a `folder` event with `running` true, ask that
folder for `state`, and apply its events. Ask for `state` again after
`lost`, and after a folder comes back. Another machine never sends
`lost`: when it comes back, its `folder` event says so.

## Notifications

A phone is notified when an agent asks something or is done, and when
nerdr itself asks, also while the app is closed. The app cannot hold a
connection open then, so the notification comes another way:

```
nerdr ──▶ nerdr-mobile watch ──▶ relay ──▶ Firebase ──▶ the phone
```

`nerdr-mobile watch` runs all the time on the connector's machine. The
relay holds the keys to Google's and Apple's push services, which a
connector on a user's machine must not.

### Pairing

There is no sign-in yet. A device is paired by registering it over the
protocol: whoever reaches the connector, today through SSH, may have its
notifications. The app needs no secret and never talks to the relay.

The connector has an Ed25519 key of its own, made the first time, and
signs what it sends the relay with it. The relay knows a connector by
that key and sends its messages only to the devices the same connector
registered.

| `op` | Parameters | Does |
|---|---|---|
| `push_register` | `platform`, `token`, `name`, `device` | Registers the device's push token (Firebase's), with `platform` `android` or `ios` and a `name` to show. The answer is `{"device":"…"}`: keep it, and send it as `device` each time the app connects, so a new token replaces the old |
| `push_set` | `device`, `on` | Turns a device's notifications off or on. A new device is on |
| `push_unregister` | `device` | Forgets a device |
| `push_devices` | | `[{"device":…,"name":…,"platform":…,"on":true}]` |

These take no `folder`: a device is notified of every folder, and of
every other machine the connector follows. Each connector gives the
device an ID of its own, and the app keeps one for each server.

### What a notification carries

Which tab and agent, and whether it asks or is done. Never what the
agent shows, or the text of nerdr's question: those can hold code and
secrets, and a notification passes through Google and Apple. The app
fetches the rest over the protocol when it is opened.

Each message reaches the app as data, every value a string (to the
relay, `badge` and `agent_num` are sent as numbers):

| Field | Is |
|---|---|
| `type` | `notify`: something needs you. `retract`: it no longer does, so take the notification away. `badge`: only the count changed |
| `key` | Names the notification, salted as `folder` is. A `notify` with the same key replaces it; a `retract` removes it |
| `kind` | Of a `notify`: `asks` (an agent asks on its screen), `done` (it finished) or `question` (nerdr asks, for a yes or no) |
| `badge` | How much needs you in all: the waiting agents and nerdr's questions. A connector counts its own; the relay sends a phone the sum of every connector that notifies it, by its push token |
| `folder` | The folder, not as its path but as its `key`, which `folders` and the `folder` event say: the first 16 hex digits of a SHA-256 of the path, or of the machine, salted with the connector's own key, so that a folder of the same path on two connectors has two |
| `tab_id`, `tab` | The tab and its name. A `question` has them only when it is about an agent |
| `agent_id`, `agent_num`, `agent_kind` | The agent, as in "2:codex". A `question` has no `agent_id` |
| `question_id`, `question_kind` | nerdr's question, as in its API |

A `notify` is also shown by the phone without the app running. Its
title is the tab's name, or "nerdr". Its text is one of the app's own
strings, `notify_asks`, `notify_done` or `notify_question`, with the
agent ("2:codex", or "" when there is none) as its argument: the app
owns the words and their language. On Android it is in the channel
`needs_you` and has `key` as its tag.

The connector waits a few seconds before a `notify`, so an agent that
asks and goes on at once is never mentioned; it says each thing once;
and what already waited when it started is counted, not announced.
When nerdr in a folder has been away for a minute, as after `quit`, its
notifications are retracted.

## Not yet in the protocol

- Sign-in, and what each device or user may do (roles). Pairing is
  whoever reaches the connector, until then.
- End-to-end encryption between the app and the connector, for the relay.
- Choosing which folders, tabs or kinds notify a device.
- Telling the app whether `watch` runs and reaches the relay.
- Encrypting a notification for the device, so that it can say more.
- What nerdr's API lacks: diffs, the task queue, a styled screen.
  (Closing a tab, terminals, agents and reviews came with
  nerdr-dev/nerdr#116: `close_tab`, `new_terminal`, `new_agent`,
  `review`, passed on by the connector as they are; closing one agent
  or terminal, `close_pane`, with nerdr-dev/nerdr#159.) For the app:
  - an event when an agent's or terminal's screen changes. The app reads
    an open screen once a second instead;
  - what an agent asks, as its choices and the keys to them. The app
    offers the usual keys without knowing which the question takes.
- For notifications: whether you are at nerdr yourself. Without it a
  phone is notified of what you are looking at, if you do not answer
  within the connector's delay.
