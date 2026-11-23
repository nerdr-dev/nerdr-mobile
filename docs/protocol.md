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
folder nerdr runs in on the machine: those nerdr runs in when the app
connects are in the welcome, and a new one arrives later with a `folder`
event.

## Requests

```json
{"id":1,"op":"state","folder":"/home/you/develop"}
```

- `id` is any JSON value, sent back with the answer.
- `folder` says which nerdr the request is for. It can be left out when
  the connector serves one folder.
- The answer is `{"id":…,"result":…}` or `{"id":…,"error":"…"}`; the
  error is a sentence for people.
- Requests are answered in the order they were sent. Events can come in
  between.

| `op` | Does |
|---|---|
| `folders` | The folders, and whether nerdr is reached in each: `[{"folder":…,"running":true,"nerdr":"v0.9.0"}]`, or `"running":false` with `error` |
| `ports` | The TCP ports programs of the user's listen on, on loopback or every address, for a preview: `[{"port":5173,"host":"127.0.0.1","pid":4242,"process":"node","command":"node …/vite","dir":"/home/you/develop/fix-login/web","http":true}]`. `host` is where to reach it from the machine; `dir` the program's working directory, to match with a tab's; `http` whether it answered an HTTP request. Linux and macOS |
| `stopped` | The folders with saved tabs where nerdr does not run, so it can be started there: `[{"folder":…,"tabs":3,"saved":"2026-11-22T22:52:11+01:00"}]`. With folders named to the connector, only those |
| `start` | Starts nerdr in `folder`, which restores its saved tabs and starts their agents. Answered once nerdr runs, or with why it could not be started; a `folder` event follows when it is reached. With folders named to the connector, only in those. It can take some seconds, and requests sent meanwhile wait |
| `push_register`, `push_set`, `push_unregister`, `push_devices` | The devices that are notified; see [Notifications](#notifications) |
| anything else | Passed to nerdr's API in `folder`, with the other fields as its parameters, and answered with nerdr's answer: `state`, `read`, `send`, `type`, `answer`, `seen`, `wake`, `repos`, `new_tab`, `quit` |

`subscribe` is refused: the connector subscribes to every folder itself.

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
| `folder` | `folder`, `running`, `nerdr`, `error` | nerdr in a folder was reached, or no longer is, or a folder was found. The connector keeps trying |
| nerdr's own | as in nerdr's API, plus `folder` | `agent`, `waiting`, `tab_opened`, `tab_closed`, `tab`, `question`, `answered`, `notice`, `lost` |

To follow along: wait for a `folder` event with `running` true, ask that
folder for `state`, and apply its events. Ask for `state` again after
`lost`, and after a folder comes back.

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

These take no `folder`: a device is notified of every folder.

### What a notification carries

Which tab and agent, and whether it asks or is done. Never what the
agent shows, or the text of nerdr's question: those can hold code and
secrets, and a notification passes through Google and Apple. The app
fetches the rest over the protocol when it is opened.

Each message reaches the app as data, every value a string:

| Field | Is |
|---|---|
| `type` | `notify`: something needs you. `retract`: it no longer does, so take the notification away. `badge`: only the count changed |
| `key` | Names the notification. A `notify` with the same key replaces it; a `retract` removes it |
| `kind` | Of a `notify`: `asks` (an agent asks on its screen), `done` (it finished) or `question` (nerdr asks, for a yes or no) |
| `badge` | How much needs you in all: the waiting agents and nerdr's questions |
| `folder` | The folder, not as its path but as the first 16 hex digits of the path's SHA-256 |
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
  `review`, passed on by the connector as they are.) For the app:
  - an event when an agent's or terminal's screen changes. The app reads
    an open screen once a second instead;
  - what an agent asks, as its choices and the keys to them. The app
    offers the usual keys without knowing which the question takes. For notifications: whether you are at nerdr
  yourself. Without it a phone is notified of what you are looking at,
  if you do not answer within the connector's delay.
