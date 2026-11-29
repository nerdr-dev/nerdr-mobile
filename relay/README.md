# relay

The server of nerdr's mobile app. It is to hold sign-in, push, and the
passing of [the protocol's](../docs/protocol.md) lines between apps and
connectors. Today it is the push gateway only: it takes notifications
from connectors and sends them to phones through Firebase Cloud
Messaging, whose keys a connector on a user's machine must not hold.

Install it with the connector's installer, which puts it in
`~/.local/bin`:

```sh
curl -fsSL https://nerdr.app/install-mobile.sh | sh -s -- --relay
```

It is also on the [releases page](https://github.com/nerdr-dev/nerdr-mobile/releases)
as `nerdr-relay-OS-ARCH.tar.gz`, for Linux and macOS; or build it:

```sh
go build -o nerdr-relay ./cmd/nerdr-relay
./nerdr-relay [--listen 127.0.0.1:8787] [--data DIR] [--fcm KEYFILE]
```

- `--listen` is the address it listens on, `127.0.0.1:8787` if left out.
- `--data` is the folder it keeps the devices in, in `devices.json`; the
  folder it runs in if left out.
- `--fcm` is the key file of a Firebase service account. Without it the
  relay logs each message it would have sent, to try the rest.
- It speaks plain HTTP: run it on the connector's machine, or behind a
  proxy that adds TLS.

## Tried, and not yet

Tried on Android with the released app (v0.1.0), through a relay with a
real Firebase project:

- FCM takes the messages as `internal/relay/fcm.go` builds them, and a
  `notify` shows on the phone with the app's string, also while the app
  is not running; tapping it opens the agent;
- a `retract` takes the notification away, as when the agent is answered
  at the desk;
- FCM's answer for a token that is no longer valid, after the app was
  uninstalled: the relay forgets the device and says it is gone, and the
  connector logs it.

`internal/relay/live_test.go` sends for real:
`FCM_KEY=KEYFILE FCM_TOKEN=TOKEN go test -tags live -run Live -v ./internal/relay/`.

Not tried, as there is no APNs key in a Firebase project yet: anything on
iOS, where a `retract` also needs the app to be woken in the background,
which iOS does not promise.

## Setting up Firebase

1. Make a project in the [Firebase console](https://console.firebase.google.com/)
   and add an Android app to it, with the package `app.nerdr.mobile`.
2. Only for iOS later: add the iOS app too, make an APNs authentication
   key in an Apple developer account, and upload it under Project
   settings, Cloud Messaging. The iOS app has notifications turned off
   for now, so it registers no device and the relay sends nothing to
   iPhones; see [the app's README](../app/README.md#ios). Skip this step
   for Android.
3. Under Project settings, Service accounts, generate a private key.
   That file is `--fcm`. Keep it on the relay only.

## The API

JSON over HTTP. Every request is signed by a connector with its Ed25519
key; the key is the connector's name here, and the relay keeps no secret
of a connector's:

```
Authorization: Nerdr-Connector KEY.TIME.SIGNATURE
```

`KEY` is the public key and `SIGNATURE` the signature, in unpadded
URL-safe base64. `TIME` is the Unix time in seconds, within five minutes
of the relay's. What is signed is four lines: the method, the path,
`TIME`, and the SHA-256 of the body in hex.

| Request | Body | Does |
|---|---|---|
| `PUT /v1/devices/ID` | `{"platform":"android","token":"…"}` | Registers a device of the connector's, or replaces its token. `ID` is 1 to 64 letters, digits, `-` and `_`; `platform` is `android` or `ios`; `token` at most 4096 bytes |
| `DELETE /v1/devices/ID` | | Forgets it |
| `POST /v1/notify` | `{"devices":["ID"],"message":{…}}` | Sends the message to those of the connector's devices, at most 20 at a time |

The answer to `notify` is `{"sent":1,"gone":[],"unknown":[]}`. `gone`
are devices whose token is no longer valid, which the relay has
forgotten; `unknown` those it did not know. An error is
`{"error":"…"}`, a sentence for people, with a status: 400 for a request
that is wrong, 401 for one not signed, 403 for too many devices, 413 for
a body over 64 KiB, 429 for too many requests, 500 when the relay itself
failed, and 502 when Firebase failed for a device and the request can be
sent again. A 502 can come after the message was sent to some of the
devices: those get it twice when it is sent again, and a `notify` with
the same key only replaces itself.

A message is what [the protocol](../docs/protocol.md#what-a-notification-carries)
says a notification carries, and nothing else: unknown fields are
dropped, a field is at most 100 bytes, and there is no field for text.
Here `badge` and `agent_num` are JSON numbers, 0 to 9999, and every
other field a string; the relay makes them strings for Firebase. `key`
is 1 to 32 hex digits, and needed but for a `badge`.

A connector may have 20 devices, and make 60 requests at once and one
more each second.

## Later

Sign-in and roles, passing the protocol's lines, and end-to-end
encryption between app and connector. The devices are behind the `Store`
interface, to move from a file to a database, and the sending behind
`Sender`, where APNs can be added beside Firebase.
