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

`folders` are the folders the connector serves; each has a nerdr of its
own.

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
| anything else | Passed to nerdr's API in `folder`, with the other fields as its parameters, and answered with nerdr's answer: `state`, `read`, `send`, `type`, `answer`, `seen`, `wake`, `repos`, `new_tab` |

`subscribe` is refused: the connector subscribes to every folder itself.

## Events

Lines with an `event` field and no `id`.

| `event` | Fields | When |
|---|---|---|
| `folder` | `folder`, `running`, `nerdr`, `error` | nerdr in a folder was reached, or no longer is. The connector keeps trying |
| nerdr's own | as in nerdr's API, plus `folder` | `agent`, `waiting`, `tab_opened`, `tab_closed`, `tab`, `question`, `answered`, `notice`, `lost` |

To follow along: wait for a `folder` event with `running` true, ask that
folder for `state`, and apply its events. Ask for `state` again after
`lost`, and after a folder comes back.

## Not yet in the protocol

- Pairing a device, and what each device or user may do (roles).
- End-to-end encryption between the app and the connector, for the relay.
- Push: registering a device, and which events notify.
- What nerdr's API lacks: closing a tab, new panes, diffs, the task
  queue, a styled screen.
