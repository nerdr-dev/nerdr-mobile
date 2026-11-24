# app

The mobile app, for Android and iOS, in Flutter. It shows which agents
wait for you and what they ask, and lets you answer them, by text or by
speech, say yes or no to nerdr, and start new tabs. It speaks [the app's
protocol](../docs/protocol.md) with the connector, over SSH, and nothing
else: never nerdr's API, and never the relay.

Android is built and tried first. iOS is built in CI, on macOS, without
signing, and the release has it as an unsigned IPA; it has not been tried
on an iPhone yet, and has no notifications (see [iOS](#ios)).

```sh
flutter test
flutter build apk --debug
flutter build ios --no-codesign   # on a Mac
flutter run
```

## iOS

The iOS app is the same app, without notifications for now:
`lib/src/push.dart` does not start Firebase on iOS, and the settings say
so. `ios/Runner/Runner.entitlements` asks for nothing, so a free Apple
ID can sign it. To run it on an iPhone:

- From a Mac: open `ios/Runner.xcworkspace`, pick your team under
  *Signing & Capabilities* (and a bundle ID of your own, if
  `app.nerdr.mobile` is taken in your account), and `flutter run
  --release` with the phone plugged in. Turn on Developer Mode on the
  phone when it asks.
- Without a Mac: sign `nerdr-mobile-unsigned.ipa` from the release with
  your Apple ID, in a tool such as Sideloadly or AltStore. With a free
  Apple ID the app stops starting after 7 days, until signed again.

On iOS, a machine on the local network (not Tailscale) needs the app to
be let reach the local network, which iOS asks about the first time.
Previews are let through on plain HTTP to the phone's loopback only
(`NSAllowsLocalNetworking`).

Later: TestFlight and notifications, which both need a paid Apple
developer account. For notifications, put back `aps-environment` in the
entitlements and `remote-notification` in `UIBackgroundModes` in
`Info.plist`, take away the iOS check in `push.dart`, and set up Firebase
as below.

## Setting it up

1. On the machine nerdr runs on, put `nerdr-mobile` (see
   [installing the connector](../README.md#1-install-the-connector-where-nerdr-runs)) in PATH or in one of
   `~/.local/bin`, `~/bin`, `~/go/bin`, `/usr/local/bin` and
   `/opt/homebrew/bin`. SSH runs commands without your login shell's PATH,
   so the app looks in those itself, and says so if it is in none. If it
   is somewhere else, give its full path as the command, under Advanced
   in the settings, as in `/opt/nerdr/nerdr-mobile serve`; the command is
   also where you name folders, to serve only those.
2. Put the phone and the machine on the same private network, such as
   [Tailscale](https://tailscale.com/). The connector opens no port; only
   SSH needs to be reached.
3. In the app, say the host, the user and the port. The app makes an SSH
   key of its own (Ed25519, kept in the phone's secure storage) and shows
   its public half: add that line to `~/.ssh/authorized_keys` on the
   machine.
4. The first time it connects, the app shows the machine's host key and
   waits for you to check it and trust it; from then on it refuses to
   connect if it changes. It can be forgotten in the server's settings.
   See [what the phone is trusted with](../README.md#what-the-phone-is-trusted-with).

### Several machines

The app connects to every server in its settings at once, and shows
their folders together: *Add a server* in the settings, and do steps 1–3
on that machine too. The app has one SSH key for all of them. Each server
has a connection, a host key and, for notifications, a device of its own.

A machine the phone cannot reach can be reached through one it can, as
nerdr's window there reaches the machines in its config's `[[servers]]`.
Under Advanced in that server's settings, say the folder nerdr runs in
there, in *Through nerdr in*. The app then runs
`nerdr-mobile serve --servers FOLDER`, and the connector shows each of
those machines, through `nerdr api --servers`
([nerdr's docs](https://nerdr.app/api/servers/)), as a folder of that
server, named by the machine. Such a machine needs only nerdr, not
nerdr-mobile, but it must take the first machine's SSH key without a
password; its folder is the one `[[servers]]` names; and there is no
preview or starting nerdr there from the app.

In the Android emulator, the machine the emulator runs on is `10.0.2.2`.

## What it does

- The waiting list: nerdr's questions first, to answer yes or no, then the
  agents that ask, then those that are done, as nerdr orders them.
- The tabs, with their agents, status, branches, pull requests and CI.
- An agent's screen, as plain text, read once a second while it is open
  (the API has no event for it). Opening it counts as looking at it
  (`seen`). Keys to answer with (`type`: 1, 2, 3, enter, esc, arrows, y, n
  and more), text typed in now with enter, or a message queued for the
  agent's prompt (`send`). Terminals are read and typed into the same way.
- In a tab: opening a terminal and starting another agent, with a first
  message if you like, both opened at once; having an agent's work
  reviewed, by the config's reviewer or one you pick; and closing the
  tab, keeping its worktree unless you say so, which nerdr refuses when
  work would be lost, and then offers to close and keep it. These are
  nerdr's API ops `new_terminal`, `new_agent`, `review` and `close_tab`
  (nerdr-dev/nerdr#116); an older nerdr says it cannot.
- A preview of a web server on the machine, as a dev server started in
  a terminal of the tab: the connector lists the ports (`ports`), those
  run in the tab's worktree first, and the app forwards the one chosen
  over its SSH connection, as `ssh -L`, to a port on the phone's
  loopback, shown in a WebView. No port is opened on the machine or
  the internet. It needs SSH to allow forwarding: not
  `no-port-forwarding` on the app's key in `authorized_keys`, nor
  `AllowTcpForwarding no` in sshd.
- Speech: a microphone button by the field, when speech is on in the
  settings. Hold it while you speak and let go, or tap it to start and
  tap again to stop. What was heard is put in the field, after what was
  there, to look over and send as before; or, with *Send at once*, sent
  as soon as it comes (as a message, or typed in with enter when the
  agent asks something or it is a terminal). See [Speech and
  privacy](#speech-and-privacy).
- Waking a tab whose agents were put to sleep, making a new tab, and
  quitting nerdr in a folder, which the app asks about first: it cannot
  start nerdr again.
- More than one folder, as the connector finds them, and more than one
  server (see [Several machines](#several-machines)).
- It connects again when the connection drops, and at once when the app
  comes back to the front.

The code: `lib/src/protocol/` is the protocol's client and nerdr's types,
`folder_state.dart` follows a folder's state with its events,
`session.dart` keeps the connection to a server, `hub.dart` those to
all of them, `transport.dart` is SSH,
`push.dart` the notifications, `voice/` speech, and `ui/` the screens.

## Speech and privacy

Speech is off until it is turned on in the settings, with one of two
engines. Either way the text goes to nerdr as typed text would, over
SSH; the sound never goes to the connector, nerdr or the machine.

- **The phone's recognizer** (Android's, through `speech_to_text`). Where
  the sound goes is the recognizer's choice, not the app's: unless the
  language is downloaded for offline speech recognition, Google's
  recognizer sends it to Google. *Prefer the phone* asks it to keep the
  sound on the phone, but that is a wish, not a promise: from Android 12,
  where the phone has an on-device recognizer, that one is used; before
  that, or without one, the usual recognizer is only asked to prefer
  offline, and may still use the network. The app cannot tell which. Android's recognizers know Norwegian as Bokmål only, so Nynorsk
  is heard as Norwegian (`nb_NO`). On iOS this would be Apple's
  recognizer, with the same caveat.
- **A provider, with your own key** (BYOK). The app records the sound
  (AAC, 16 kHz mono, in the app's cache, deleted once sent) and sends it
  from the phone straight to the provider, as
  `POST <URL>/audio/transcriptions`, multipart with `file`, `model`, and
  `language` and `prompt` if set: the OpenAI-compatible endpoint, which
  OpenAI (`gpt-4o-transcribe`, `whisper-1`), Groq (`whisper-large-v3`)
  and self-hosted servers such as faster-whisper's have. The provider
  sees the sound and the text, under its own terms; nothing else does.
  The key is kept in the phone's secure storage (Keystore on Android,
  Keychain on iOS), one for each provider, and never in the preferences
  or the logs, and is sent to that provider's URL only.

The language can be automatic, which copes best with Norwegian mixed with
English technical words, or locked to Nynorsk, Bokmål or English. For
BYOK, *Words it should know* is sent as the prompt: Whisper takes it as
context and follows its spelling and style, so writing it in Nynorsk
helps it answer in Nynorsk.

Not tried yet on a phone: the recording, the recognizer, and the
providers' answers to `language=nn`. The client is tested against a
fake server (`test/transcription_test.dart`).

Later, perhaps: Whisper or Parakeet on the phone (whisper.cpp or
sherpa-onnx), and short spoken commands (*ja*, *nei*, *ein*, *to*,
*stopp*) turned into the keys the app sends.

## Trying it without nerdr

`tool/fake_nerdr.py` plays nerdr for the connector, with two tabs whose
agents work, ask and finish by themselves:

```sh
nerdr-mobile serve --nerdr app/tool/fake_nerdr.py
```

`test/ssh_e2e_test.dart` runs the app's side against it over real SSH,
when given an sshd that takes the test's key; see the test for how.

## Notifications

Push comes through Firebase Cloud Messaging, on Android (and later
iOS, which has none yet: see [iOS](#ios)), from the relay; see [the protocol](../docs/protocol.md#notifications). A token is
of the Firebase project the app started Firebase with, and only a relay
with that project's service account key can send to it. Firebase and the
relay are for notifications only: the rest of the app works over SSH
without them.

### A project of your own, in the released app (Android)

The released APK is built with a Firebase project, but nobody runs a
relay for it that you can use. To have notifications through a relay of
your own, without building the app:

1. Make a project in the [Firebase console](https://console.firebase.google.com/),
   and add an Android app to it with the package `app.nerdr.mobile`.
2. Download its `google-services.json`, and in the app's settings, under
   Notifications, *Import google-services.json…* (or paste its text).
   Close the app fully and open it again: Firebase cannot change project
   while the app runs. The app takes the project ID, the project number,
   the app ID and the API key from it, and keeps them; *Use the app's
   own* goes back.
3. In the console, under Project settings → Service accounts, generate a
   private key, and run [the relay](../relay/README.md) with it,
   `nerdr-relay --fcm KEYFILE`, and on each machine
   `nerdr-mobile watch --relay URL`.

With a new project the app has a new token, which it registers with each
server's connector when it next connects, in place of the old one, under
the same device ID.

On Android, Firebase is not started by Android before the app
(`FirebaseInitProvider` is taken out of the manifest), but by the app
itself, in `lib/src/push.dart` and `lib/src/firebase_project.dart`: with
the project chosen in the settings, or else with the `google-services.json`
the app was built with. The handler of messages in the background, which
runs without the rest of the app, reads the choice from the preferences
itself. When iOS has notifications, it will have only the project the
app was built with, for APNs needs the key of the app's publisher.

### Building with Firebase

Firebase is not in the repository, and the app builds and runs without
it; such a build has notifications only through a project imported as
above. To build it in:

1. Make a project in the [Firebase console](https://console.firebase.google.com/)
   and add an Android app with the package `app.nerdr.mobile`, and an iOS
   app with the bundle ID `app.nerdr.mobile`.
2. Put `google-services.json` in `android/app/`, and
   `GoogleService-Info.plist` in `ios/Runner/` (and add it to the Runner
   target in Xcode). Both are ignored by git.
3. For iOS, upload an APNs key to Firebase, and turn on the Push
   Notifications capability, after doing what [iOS](#ios) says to
   bring notifications back.
4. Run the relay with the service account key, and `nerdr-mobile watch`
   with `--relay`: see [the relay](../relay/README.md).

### How it works

With Firebase there, the app asks for leave to notify, and registers its
token with the connector (`push_register`) each time it connects, and
when Firebase gives it a new one; the device ID the connector gives is
kept. The settings turn this device's notifications on and off
(`push_set`), and forget other devices.

- A notification's text is the app's own, in
  `android/app/src/main/res/values/strings.xml` and
  `ios/Runner/en.lproj/Localizable.strings`, for the phone shows it when
  the app does not run. On Android it is in the channel `needs_you`,
  which the app makes.
- A tapped notification opens its agent, found by the folder's hash and
  the agent's ID once the folder's state has come.
- A `retract` takes the notification with its key away: on Android with
  the tag FCM gave it, on iOS by its identifier, in
  `ios/Runner/AppDelegate.swift`, which also sets the count from `badge`.
- While the app is open it shows no notifications itself: you see what
  needs you there.

### Not tried

There has been no Firebase project, phone or Apple account to try with,
so none of this is known to work:

- a notification arriving and showing, with the app's text, on Android
  and iOS, and tapping it;
- a `retract` or `badge` handled while the app is in the background or
  closed. On Android they are data messages of normal priority, and can
  come late while the phone sleeps. On iOS the app is not promised to be
  woken at all, and the native channel the Dart side calls is registered
  only in the app's own engine;
- the count on Android, which comes with each notification only;
- notifications on iOS at all: the iOS app has them turned off.

The app cannot tell whether `watch` runs and reaches the relay, so it
never says notifications work, only whether this device is registered.
