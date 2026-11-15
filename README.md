# nerdr-mobile

A mobile app for [nerdr](https://github.com/nerdr-dev/nerdr): see which
agents wait for you, read what they ask, answer, and start new work from
your phone.

Early work. The connector runs; the app and the relay are not started.

## Parts

| Folder | What | State |
|---|---|---|
| `connector/` | Runs on the machine nerdr runs on. Talks to nerdr through `nerdr api`, and to the app in [the app's protocol](docs/protocol.md). Go | Passes requests and events for one or more folders; watches for what needs you, but does not reach a phone yet |
| `app/` | The app, for Android and iOS. Flutter | Not started |
| `relay/` | A hosted server for sign-in, push and passing lines between apps and connectors, so several people can work together | Not started |
| `docs/` | The protocol the parts share | Draft |

```
app ──SSH──▶ nerdr-mobile serve ──▶ nerdr api ──▶ nerdr
```

The app reaches the connector over SSH, so the connector opens no port
and SSH decides who gets in. nerdr itself is not changed: what the app
needs and nerdr's API lacks is added to the API in nerdr's repository.

## Try the connector

Start nerdr in a folder, then, from a terminal that is not one of
nerdr's own (nerdr refuses its agents and terminals the API):

```sh
cd connector
go build -o nerdr-mobile ./cmd/nerdr-mobile
echo '{"id":1,"op":"folders"}' | ./nerdr-mobile serve ~/develop
```

From another machine, as the app will:

```sh
ssh box nerdr-mobile serve ~/develop
```

SSH runs commands without your login shell's PATH; if `nerdr` is not
found, say where it is with `--nerdr /path/to/nerdr`.

## Try the watcher

`watch` is the connector as a service. It follows the same folders all
the time and says when an agent asks something or is done, and when
nerdr itself asks. Until the relay is there to send that to a phone, it
prints each message as a line of JSON:

```sh
./nerdr-mobile watch ~/develop
```

```json
{"type":"notify","key":"5f0c2a9e41d7b3aa","kind":"asks","badge":1,"folder":"/home/you/develop","tab_id":"9f3c01aa","tab":"fix-login","agent_id":"9f3c01aa","agent_num":1,"agent_kind":"claude"}
{"type":"retract","key":"5f0c2a9e41d7b3aa","badge":0}
```

- A message says which tab and agent, never what the agent shows: that
  can hold code and secrets, and a notification passes through Google
  and Apple.
- Something must have needed you for `--delay` (5 seconds) before it is
  said, so an agent that asks and goes on at once is not mentioned.
- Each thing is said once. When it no longer needs you, for example
  because you answered at your desk, a `retract` takes the notification
  away.
- What already waits when `watch` starts is counted in `badge`, not
  announced.

## Tests

```sh
cd connector && go test ./...
```

## Licence

Apache-2.0; see [LICENSE](LICENSE).
