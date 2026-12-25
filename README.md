# Rungic Link

Rungic Link grew out of [Rungic](https://github.com/kevinzhow/Rungic). It pairs a computer or another phone with an
Android phone, and that phone does not have to run Rungic.

From the paired device you get:

- texts;
- calls, with the call's sound on the paired device;
- Android's own screen, to view and control;
- the phone's Linux desktop, on a phone with the Rungic image;
- pushes to the iPhone and Android apps while they are away.

One device can pair with several phones and use them together:

- one list of every phone's texts, and one of every phone's calls;
- every phone's screens, several open at once in tabs;
- each phone marked with its own colour and name.

It works on the local network, or at an address you type (for example over a VPN such as
[Tailscale](https://tailscale.com)).

The phone can be:

- a rooted phone with the Rungic image: the gateway runs on the phone itself;
- an ordinary Android phone without root: the gateway runs on another Linux computer.

What each can do is in [The gateway and Rungic](#the-gateway-and-rungic).

## In this repository

| Path | What |
|---|---|
| `app/` | The Flutter client for macOS, iOS and Android (`rungic_link_desktop`), with its Swift package `app/packages/rungic_link_native` |
| `packages/rungic_ui/` | Rungic's design system for Flutter (tokens, components, icons), a mirror of Rungic's `desktop/design` |
| `gateway/` | The gateway the apps pair with and talk to (Python's standard library; python3-dbus if it is there), its launchers, its user unit and its tests |
| `services/` | Rungic's phone services, copied from Rungic: calls, device, clipboard and Android's screen, and the launcher that starts them as Android's shell user; built with scrcpy's server into one APK (`services/build-apk.sh`), with their tests (`services/test.sh`) |
| `helper/` | Rungic 助手 (`rungic_helper`), copied from Rungic: the Android app that starts the services on a phone without root and links the phone to the gateway in gateway mode; built with the services APK as an asset (`helper/build-apk.sh`) |
| `relay/` | The push relay between gateways and APNs/FCM (Swift, Vapor) |
| `docs/` | The protocol and the design: [123](docs/123-rungic-link.md) (pairing, connection, texts, calls, remote desktop), [125](docs/125-rungic-link-push.md) (pushes) |

## The gateway and Rungic

The gateway is what Rungic Link's apps pair with. It reaches the phone through Rungic's own
services. There are two setups:

- **A rooted phone with the Rungic image.** The gateway runs on the phone itself, in Rungic's Linux
  container, and Rungic starts the services on the Android side by itself (the device and call
  services run as root, the clipboard and screen services as the shell user).
- **An ordinary Android phone without root (Rungic's gateway mode).** The gateway runs on another
  Linux computer, such as a home server. On the phone, Rungic's services run with the shell user's
  permissions (what `adb shell` gets), and the Rungic helper app starts them through the phone's own
  wireless debugging. The helper app connects out to the gateway and passes its traffic on to those
  services only. While the phone is plugged into the gateway's computer over USB, that connection
  goes through the cable (an `adb reverse` port); otherwise it goes over the network.

The gateway side of gateway mode is in this repository:

- `gateway/rungic_link/phone_link.py`: the phone's link to the gateway. The gateway loads it only when
  `RUNGIC_PHONE_LINK` is set.
- Its tests: `gateway/tests/test_phone_link.py`, and the gateway-mode tests in
  `gateway/tests/test_rungic_link.py` and `app/test/gateway_mode_test.dart`.
- What the gateway tells the apps about the phone in gateway mode: [docs/123 §10](docs/123-rungic-link.md).

The helper app is in `helper/`, copied from Rungic; Rungic keeps its own copy until it switches to this one. The
design of its link to the gateway ([Rungic docs/129](https://github.com/kevinzhow/Rungic/blob/main/docs/129-gateway-mode.md)) is in Rungic.

What each kind of phone can do ("not tried" means there is no record of a test through the
gateway yet):

| | Rooted phone | Without root (gateway mode) |
|---|---|---|
| Texts: list, read, send | Yes | Listing: yes. Opening a conversation and sending: not tried |
| Calls: dial, answer, hang up | Yes | Yes |
| Call sound on the paired device | Yes | Yes |
| Keypad tones (DTMF) during a call | Yes, sent as network signalling | Played into the call's sound; not tried through the gateway |
| Two calls at once (call waiting, dual SIM) | Yes | Not tried. By design neither call can be hung up, and a call can be answered only while it is the only one ringing |
| The phone's Linux desktop (remote desktop) | Yes | No: there is no Linux desktop |
| Android's screen: view and control | Yes | Yes, only while the phone is plugged into the gateway's computer over USB |
| Files on the phone (from Android's screen) | Yes | Not tried |
| Clipboard sync with Android (while Android's screen is open) | Yes | Phone to paired device: yes. The other way: not tried |
| Battery and device status | Yes | Yes |
| Linux-side extras: desktop boost, "show Linux" during a call, Linux microphone, camera and speaker | Yes | No |
| After the phone restarts | The services start by themselves | The services must be started again; the helper app does it through wireless debugging (not tried with the gateway) |

Neither setup can mute a call from the paired device: the gateway answers `call.mute` with
`unavailable`.

Gateway mode was tested on 2026-12-23 with an unrooted Moto X70 Air Pro (Android 17, SELinux
enforcing) and a Linux home server as the gateway; the rooted setup on a Moto G100 with the Rungic
image.

The gateway has its own copies of the Rungic components it uses, in `gateway/platform/` (copied
from Rungic unchanged), and loads them from there first:

- `rungic_platform_transport` and `rungic_services`: texts, device state and files;
- `cellular_audio`: calls and their sound, through Rungic's CallDaemon;
- `rungic-android-host`: Android's screen, its clipboard and rotation. For now Rungic still starts
  its own copy of it.

`rungic-remote`, the Linux desktop's RDP host, is found where Rungic installs it.

In gateway mode, the host tool `gateway/bin/rungic-gateway` (copied from Rungic) runs the gateway on the
other computer. It sets `RUNGIC_PHONE_LINK` and names the services' token in `RUNGIC_SERVICES_TOKEN_FILE`
(Rungic docs/126 §3).

The push relay's address and certificate pin come
from `/usr/share/rungic-link/push.json` or from `~/.config/rungic-link/config.json`; with neither, the
gateway sends no pushes. Rungic's main branch installs no `push.json`.

Rungic builds its image package from a pinned commit of this repository (`gateway/install.sh`).

## Related projects

- [Rungic](https://github.com/kevinzhow/Rungic): the project Rungic Link grew out of; the phone image of the rooted setup, and the source of the services the gateway talks to on the phone.
- [RemoteSurfaceKit](https://github.com/kevinzhow/RemoteSurfaceKit): the RDP session and view behind the remote desktop and Android's screen; the native engine it loads is not public.
- [charcoal-flutter](https://github.com/kevinzhow/charcoal-flutter): the app shell's design system (`charcoal_ui`).
- [scrcpy](https://github.com/Genymobile/scrcpy): its server shows and controls Android's own screen.
- [Tailscale](https://tailscale.com): one way to reach the gateway at a typed address when it isn't on the same network.

## Development

The Flutter version is in `.fvmrc`.

```sh
(cd app && flutter test)
(cd packages/rungic_ui && RUNGIC_SRC=<Rungic checkout> flutter test)
RUNGIC_SRC=<Rungic checkout> python3 -m pytest -q gateway/tests
(cd relay && swift test)          # or: docker run --rm -v "$PWD/relay:/src" -w /src swift:6.2-noble swift test
```

Without `RUNGIC_SRC`, the tests that read Rungic's own code (its design system's QML and icons,
`own-network`) are skipped. The app depends on
[RemoteSurfaceKit](https://github.com/kevinzhow/RemoteSurfaceKit) (`remote_surface_kit`, a git dependency in
`app/pubspec.yaml`). The native engine it loads is not public; builds without it (no `RUNGIC_RDP_NATIVE`) work, but
they have no remote desktop and no Android's screen, and so none of what is on Android's screen page: its
clipboard sync, the files panel and dropping files. macOS and iOS builds need a Mac
(`app/tool/build-macos.sh`, `app/tool/build-ios.sh`); Android: `app/tool/build-android.sh`.

Store builds:

- macOS and iOS: `app/tool/build-macos.sh archive` and `app/tool/build-ios.sh archive` make a signed
  App Store Connect package; they never upload it.
- Android: `app/tool/build-android.sh` signs with the upload key that `app/android/key.properties`
  names, when that file exists (it is never committed); without it, with the debug key.
