# nerdr-mobile

A mobile app for [nerdr](https://github.com/nerdr-dev/nerdr): see which
agents wait for you, read what they ask, answer, and start new work from
your phone.

Early work. The connector runs, the relay as a push gateway, and the app
on Android; none is tried against a real nerdr or Firebase yet.

## Parts

| Folder | What | State |
|---|---|---|
| `connector/` | Runs on the machine nerdr runs on. Talks to nerdr through `nerdr api`, and to the app in [the app's protocol](docs/protocol.md). Go | Passes requests and events for one or more folders; watches for what needs you and tells the relay |
| `app/` | The app, for Android and iOS. Flutter | The waiting list, tabs, an agent's screen, answering, new tabs; push without Firebase set up. Android only built; see [app/](app/README.md) |
| `relay/` | A server for sign-in, push and passing lines between apps and connectors, so several people can work together. Go | The push gateway only; never tried against Firebase itself |
| `docs/` | The protocol the parts share | Draft |

```
app ──SSH──▶ nerdr-mobile serve ──▶ nerdr api ──▶ nerdr
app ◀── Firebase ◀── relay ◀── nerdr-mobile watch ◀── nerdr api ◀── nerdr
```

The connector runs on the same machine as nerdr. The app reaches it over
SSH, so the connector opens no port and SSH decides who gets in. To
reach the machine from a phone anywhere without opening it to the
internet, put both on a private network such as
[Tailscale](https://tailscale.com/). nerdr itself is not changed: what the app
needs and nerdr's API lacks is added to the API in nerdr's repository.

## Try the connector

Start nerdr in a folder, then, from a terminal that is not one of
nerdr's own (nerdr refuses its agents and terminals the API):

```sh
cd connector
go build -o nerdr-mobile ./cmd/nerdr-mobile
echo '{"id":1,"op":"folders"}' | ./nerdr-mobile serve
```

With no folder named, the connector serves every folder nerdr runs in,
and finds new ones as nerdr is started in them. To serve only some, name
them: `./nerdr-mobile serve ~/develop`.

From another machine, as the app will:

```sh
ssh box nerdr-mobile serve
```

The app connects to several such machines at once. It can also reach the
machines in `[[servers]]` of nerdr's config on `box` through `box`
alone, when the connector is started with the folder nerdr runs in
there:

```sh
ssh box nerdr-mobile serve --servers ~/develop
```

The connector then follows those machines through
[`nerdr api --servers`](https://nerdr.app/api/servers/) too, each a
nerdr more, named by its machine. `watch` takes `--servers` the same
way, so they notify too.

SSH runs commands without your login shell's PATH. The connector looks
for `nerdr` in `~/.local/bin` too; if it is somewhere else, say where
with `--nerdr /path/to/nerdr`.

## Notifications

`watch` is the connector as a service. It follows the same folders all
the time and says when an agent asks something or is done, and when
nerdr itself asks. Without a relay it prints each message as a line of
JSON:

```sh
./nerdr-mobile watch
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
- When nerdr in a folder has been away for a minute, because it was
  quit, what needed you there is retracted.

To reach a phone, the messages go to the [relay](relay/README.md), which
sends them on through Firebase. For now the relay runs on the same
machine:

```sh
cd relay && go build -o nerdr-relay ./cmd/nerdr-relay
./nerdr-relay --data ~/.local/share/nerdr-relay    # add --fcm KEYFILE to really send
./nerdr-mobile watch --relay http://127.0.0.1:8787
```

The devices are those the app registered over
[the protocol](docs/protocol.md#notifications). Until there is an app,
register one by hand, with any token, and see the relay log what it
would send:

```sh
echo '{"id":1,"op":"push_register","platform":"android","token":"x","name":"test"}' |
  ./nerdr-mobile serve
```

The connector keeps its devices and its key in `~/.config/nerdr-mobile`.

To keep `watch` running, make it a service, for example with systemd in
`~/.config/systemd/user/nerdr-mobile.service`:

```ini
[Unit]
Description=nerdr-mobile watch

[Service]
ExecStart=%h/bin/nerdr-mobile watch --relay http://127.0.0.1:8787
Restart=always

[Install]
WantedBy=default.target
```

```sh
systemctl --user enable --now nerdr-mobile
loginctl enable-linger    # so it runs while you are not logged in
```

## Tests

```sh
cd connector && go test ./...
cd relay && go test ./...
cd app && flutter test
```

## Licence

Apache-2.0; see [LICENSE](LICENSE).
