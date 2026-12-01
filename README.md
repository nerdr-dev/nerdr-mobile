# nerdr-mobile

[![CI](https://github.com/nerdr-dev/nerdr-mobile/actions/workflows/ci.yml/badge.svg)](https://github.com/nerdr-dev/nerdr-mobile/actions/workflows/ci.yml)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache_2.0-blue.svg)](LICENSE)

**[nerdr](https://github.com/nerdr-dev/nerdr) on your phone: see which
agents wait for you, read what they ask, answer them, and start new work,
away from your desk.**

nerdr-mobile is a companion to nerdr, not a tool of its own. It needs
nerdr on a machine you can reach over SSH: the app shows the tabs,
agents and questions of that nerdr, and does nothing without it.
If you do not use nerdr yet, [start there](https://nerdr.app/start/install/).

<p>
  <img src="docs/screenshots/home.png" width="240" alt="The waiting list: the agents that ask and those that are done, across folders and tabs">
  <img src="docs/screenshots/agent.png" width="240" alt="An agent's screen, with its question and the keys to answer with">
  <img src="docs/screenshots/tabs.png" width="240" alt="A tab, with its agents, terminals, branch and status">
</p>

## What it does

- **The waiting list**: nerdr's own questions first, to answer yes or no,
  then the parts an agent asks to split off into new tabs, then the
  agents that ask something, then those that are done; the tabs below,
  by repository. A bell mutes this phone's notifications on every
  server at once.
- **An agent's screen**, as text, with keys to answer with (1, 2, 3,
  enter, esc, arrows, y, n…), text typed in, or a message queued for the
  agent. Attach an image or another file: it is kept on the machine, and
  its path put in what you write, for the agent to read. Terminals the same way. A swipe past the end scrolls a program
  that keeps its own screen, and a strip switches between a tab's agents
  and terminals, or to another worktree that needs you.
- **Tabs**: their agents, branches, pull requests and CI. Start a new tab,
  open a terminal or another agent in one, have an agent's work reviewed,
  close one agent or terminal, or the tab, wake one that sleeps.
- **Spinoffs**: when an agent asks to split its work off into new tabs,
  make a tab for each part, or skip it, as nerdr's own dialog does.
- **Starting nerdr**: a folder where nerdr no longer runs, but has saved
  tabs, is started again from the phone, with its tabs and agents; and
  nerdr in a folder can be quit.
- **A new repository**, from the phone: made on the machine with a first
  commit, and on GitHub too if you like, then a tab in it with an agent
  on its first task. Say it is a web app, and the agent is asked to start
  its dev server for a preview. When you like it, push its branch to
  GitHub from the tab, which makes the repository there first if it has
  none, and can open a pull request. That works for any tab's branch,
  and needs `gh` signed in on the machine (`gh auth login`).
- **Previews** of a dev server on the machine, forwarded over the SSH
  connection and shown in the app. No port is opened on the machine or
  to the internet: only one on the phone's loopback, while it is shown
  (see [what the phone is trusted with](#what-the-phone-is-trusted-with)).
- **Speech**: hold the microphone and talk to an agent, with the phone's
  recognizer or your own provider's key.
- **Several machines** at once, and the machines behind one, as nerdr's
  `[[servers]]` reach them.

## How it works

```
phone ──SSH──▶ nerdr-mobile serve ──▶ nerdr api ──▶ nerdr
```

The app connects over SSH to the machine nerdr runs on, and runs the
*connector*, `nerdr-mobile serve`, there. The connector talks to nerdr
through `nerdr api`, and to the app in [the app's protocol](docs/protocol.md).
It opens no port, keeps no server running, and SSH decides who gets in:
the app has a key of its own, which you add to `authorized_keys`.

To reach the machine from anywhere without opening it to the internet,
put the phone and the machine on a private network such as
[Tailscale](https://tailscale.com/).

## Set up

You need nerdr running on a Linux or macOS machine, and an Android phone
or an iPhone. The iPhone app has no notifications yet.

### 1. Install the connector, where nerdr runs

```sh
curl -fsSL https://nerdr.app/install-mobile.sh | sh
```

It puts `nerdr-mobile` in `~/.local/bin`. Or with Homebrew,
`brew install nerdr-dev/tap/nerdr-mobile`, or with Go 1.27 or newer,
`go install github.com/nerdr-dev/nerdr-mobile/connector/cmd/nerdr-mobile@latest`.
The archives are also on the [releases page](https://github.com/nerdr-dev/nerdr-mobile/releases),
for Linux and macOS, amd64 and arm64. The installer checks each download
against the release's `checksums.txt`; `NERDR_MOBILE_VERSION=v0.1.0`
picks a release instead of the latest, and `NERDR_MOBILE_INSTALL_DIR`
another folder than `~/.local/bin`. `nerdr-mobile version` says which
you have.

SSH runs commands without your login shell's PATH, so the app looks for
`nerdr-mobile` in `~/.local/bin`, `~/bin`, `~/go/bin`, `/usr/local/bin`
and `/opt/homebrew/bin` itself. The connector looks for `nerdr` in
`~/.local/bin` too.

### 2. Install the app

**Android**: download `nerdr-mobile.apk` from the
[latest release](https://github.com/nerdr-dev/nerdr-mobile/releases/latest)
on the phone, open it, and allow installing from that source when Android
asks. There is no Play Store or App Store version yet. Later releases
install over it, as updates.

**iPhone**: there is no App Store or TestFlight version yet. The release
has `nerdr-mobile-unsigned.ipa`, which you sign and install with your own
Apple ID, with a tool such as [Sideloadly](https://sideloadly.io/) or
[AltStore](https://altstore.io/); with a free Apple ID it must be signed
again every 7 days. Or build it yourself on a Mac: `cd app && flutter run
--release` with the iPhone plugged in, after choosing your team under
*Signing & Capabilities* in `ios/Runner.xcworkspace`. The iPhone app has
no notifications yet.

### 3. Connect

1. Make sure SSH works from the phone's network to the machine, for
   example with both on Tailscale. In the Android emulator, the machine
   it runs on is `10.0.2.2`.
2. In the app, add a server: the host, the user and the port.
3. The app makes an SSH key of its own (Ed25519, kept in the phone's
   secure storage) and shows its public half. Add that line to
   `~/.ssh/authorized_keys` on the machine.
4. Connect. The first time, the app shows the machine's host key and
   waits: check it against the machine's own, and trust it. From then on
   the app takes no other key, and refuses to connect if it changes.
   On the machine, this prints its keys:

   ```sh
   for f in /etc/ssh/ssh_host_*_key.pub; do ssh-keygen -lf "$f"; done
   ```

Start nerdr in a folder on the machine, as you always do, and it shows
up in the app. The connector serves every folder nerdr runs in, and
finds new ones as nerdr is started. To serve only some, give the command
under *Advanced* in the server's settings, as in
`nerdr-mobile serve ~/develop`.

<p>
  <img src="docs/screenshots/settings-server.png" width="240" alt="A server's settings: host, user, port and the app's public key">
  <img src="docs/screenshots/new-tab.png" width="240" alt="Starting a new tab from the phone">
  <img src="docs/screenshots/home-dark.png" width="240" alt="The waiting list in dark mode">
</p>

### Several machines

The app connects to every server in its settings at once, and shows
their folders together: *Add a server*, and do the steps above on that
machine too. One SSH key serves them all.

A machine the phone cannot reach can be reached through one it can, as
nerdr reaches the machines in its config's `[[servers]]`. Under
*Advanced* in that server's settings, say the folder nerdr runs in there,
in *Through nerdr in*. The app then runs
`nerdr-mobile serve --servers FOLDER`, and the connector follows those
machines through [`nerdr api --servers`](https://nerdr.app/api/servers/),
each a folder named by its machine. Those machines need only nerdr, not
the connector. This needs a nerdr newer than v0.6.0.

See [the app's README](app/README.md) for all it does, how speech treats
your sound and keys, and its code.

## What the phone is trusted with

The phone is trusted as you are at the machine. Know what that means
before you add its key:

- **The app's SSH key is a login.** A line in `authorized_keys` lets its
  holder run any command as you, not only the connector. Whoever has the
  phone unlocked has that: the app has no lock of its own, so the
  phone's lock is the lock.
- **The connector is not a sandbox.** Through it the app opens terminals
  and types in them, and answers agents. Naming folders to
  `nerdr-mobile serve` chooses what is shown, not what can be done.
- **A preview opens a port on the phone.** While a preview is shown, the
  port of the machine it shows is reached at a port of the phone's
  loopback, with no password. Another app on the phone could reach it
  for that time. Preview dev servers, not things that give more away.
- **If the phone is lost,** take its line out of `authorized_keys` on
  each machine. A new key is made in the app's settings.

The key can be held to the connector and to previews, so that it is not
a shell by itself, with options before it in `authorized_keys`:

```
restrict,port-forwarding,permitopen="127.0.0.1:*",permitopen="[::1]:*",permitopen="localhost:*",command="~/.local/bin/nerdr-mobile serve" ssh-ed25519 AAAA… nerdr-mobile
```

SSH then runs that command whatever the app asks for, so the command
and *Through nerdr in* of the server's settings do nothing: put
`--servers FOLDER` and any folders in the line instead. It narrows what
a stolen key does directly; it does not undo the point above, as the
connector still opens terminals.

## Notifications

Push notifications, when an agent asks something or is done, go through
Firebase and a relay that you run yourself, with a Firebase project of
your own: there is no relay run for others. The released Android app
takes your project's `google-services.json` in its settings, so it need
not be built; see [the app's README](app/README.md#notifications). Push is
only for notifications: the rest of the app works over SSH without it.

```
phone ◀── Firebase ◀── relay ◀── nerdr-mobile watch ◀── nerdr api ◀── nerdr
```

`nerdr-mobile watch` is the connector as a service. It follows the same
folders all the time and says when an agent asks something or is done,
and when nerdr itself asks. The [relay](relay/README.md) sends that on
through Firebase, whose keys a connector on your machine must not hold.

- A notification says which tab and agent, never what the agent shows:
  that can hold code and secrets, and a notification passes through
  Google and Apple.
- Something must have needed you for `--delay` (5 seconds) before it is
  said, so an agent that asks and goes on at once is not mentioned.
- When it no longer needs you, for example because you answered at your
  desk, the notification is taken away.

In short: make a Firebase project, add an Android app to it with the
package `app.nerdr.mobile`, download its `google-services.json` and
import it in the app's settings, then restart the app. Generate a service
account key for the project (Project settings → Service accounts), and
run the relay with it and `watch` with the relay. The installer puts
`nerdr-relay` in `~/.local/bin` too with `--relay`; it is also on the
[releases page](https://github.com/nerdr-dev/nerdr-mobile/releases) as
`nerdr-relay-OS-ARCH.tar.gz`, or build it with `cd relay && go build -o
nerdr-relay ./cmd/nerdr-relay`:

```sh
curl -fsSL https://nerdr.app/install-mobile.sh | sh -s -- --relay
nerdr-relay --data ~/.local/share/nerdr-relay --fcm KEYFILE
nerdr-mobile watch --relay http://127.0.0.1:8787
```

`watch` takes what `serve` takes too: folders, to follow only those,
and `--servers FOLDER`, to follow the machines behind this one; give it
the same as the app's command for that server. Run it as the same user
as `serve`: both keep the devices and the connector's key in
`~/.config/nerdr-mobile` (`~/Library/Application Support/nerdr-mobile`
on macOS). The relay keeps its own in `--data`, the folder it runs in
if left out.

Without `--relay`, `watch` prints each message as a line of JSON, to see
what it would send. Those lines have the folder's path and the machine
as they are; what goes to the relay has the folder only as a salted
hash, and no machine. To keep it running, make it a service, for example
with systemd in `~/.config/systemd/user/nerdr-mobile.service`:

```ini
[Unit]
Description=nerdr-mobile watch

[Service]
ExecStart=%h/.local/bin/nerdr-mobile watch --relay http://127.0.0.1:8787
Restart=always

[Install]
WantedBy=default.target
```

```sh
systemctl --user enable --now nerdr-mobile
loginctl enable-linger    # so it runs while you are not logged in
```

More on Firebase in the app, and on building it in, is in
[the app's README](app/README.md#notifications).

## State

Early. Notifications have been tried on Android, with the released app
and a real Firebase project (see [the relay](relay/README.md#tried-and-not-yet));
the iPhone app has none, and is built in CI, but not yet tried on a
phone.
The protocol between app and connector may still change: use the same
release of both.

## Repository

| Folder | What |
|---|---|
| [`connector/`](connector/) | `nerdr-mobile`, on the machine nerdr runs on. Go |
| [`app/`](app/README.md) | The app, for Android and iOS. Flutter |
| [`relay/`](relay/README.md) | The push gateway between `watch` and Firebase. Go |
| [`docs/`](docs/protocol.md) | The protocol the app and the connector speak |

nerdr itself is not changed for the app: what the app needs and nerdr's
API lacks is added to the API in nerdr's repository.

### Build and test

From the repository's root:

```sh
(cd connector && go build -o nerdr-mobile ./cmd/nerdr-mobile && go test ./...)
(cd relay && go test ./...)
(cd app && flutter test && flutter build apk --debug)
(cd app && flutter build ios --no-codesign)   # on a Mac
```

Try the connector by hand, from a terminal that is not one of nerdr's
own (nerdr refuses its agents and terminals the API):

```sh
echo '{"id":1,"op":"folders"}' | connector/nerdr-mobile serve
```

To try the app without nerdr, `app/tool/fake_nerdr.py` plays it, with two
tabs whose agents work, ask and finish by themselves:
`connector/nerdr-mobile serve --nerdr app/tool/fake_nerdr.py`. Its
repositories are in `FAKE_NERDR_ROOT`, `~/develop` if not set.
`--nerdr` names the nerdr program to `serve` and `watch` whenever it is
not on the PATH or in `~/.local/bin`.

### Releasing

Each merge to `main` is released by
[the release workflow](.github/workflows/release.yml), as the next patch
version after the newest `vX.Y.Z` tag (`v0.1.0` for the first); a change
of only Markdown or `docs/` is not, but can be released by hand from
*Actions → Release → Run workflow*. For a new minor or major version,
push its tag yourself: `git tag v0.2.0 && git push origin v0.2.0`. It
builds the connector and the relay for Linux and macOS, the signed APK
and the unsigned IPA, tags the commit once they have passed, and puts
them on one GitHub release with `checksums.txt`. It needs these
secrets:

| Secret | What |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | The release keystore, `base64 -w0 upload.jks` |
| `ANDROID_KEYSTORE_PASSWORD` | Its password, also the key's |
| `ANDROID_KEY_ALIAS` | The key's alias |
| `GOOGLE_SERVICES_JSON_BASE64` | Optional: Firebase for the app |
| `HOMEBREW_TAP_TOKEN` | Optional: to update `nerdr-dev/homebrew-tap` |

## Licence

Apache-2.0; see [LICENSE](LICENSE).
