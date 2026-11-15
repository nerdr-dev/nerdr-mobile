# nerdr-mobile

A mobile app for [nerdr](https://github.com/nerdr-dev/nerdr): see which
agents wait for you, read what they ask, answer, and start new work from
your phone.

Early work. The connector runs; the app and the relay are not started.

## Parts

| Folder | What | State |
|---|---|---|
| `connector/` | Runs on the machine nerdr runs on. Talks to nerdr through `nerdr api`, and to the app in [the app's protocol](docs/protocol.md). Go | Passes requests and events for one or more folders |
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

## Tests

```sh
cd connector && go test ./...
```

## Licence

Apache-2.0; see [LICENSE](LICENSE).
