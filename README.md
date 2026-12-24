# Rungic Link

Rungic Link pairs a computer or another phone with a [Rungic](https://github.com/kevinzhow/Rungic) phone: texts, calls (with the call's
sound on the paired device), remote desktop and Android's own screen, on the local network or over
[Tailscale](https://tailscale.com), plus pushes while the app is away.

| Path | What |
|---|---|
| `app/` | The Flutter client for macOS, iOS and Android (`rungic_link_desktop`), with its Swift package `app/packages/rungic_link_native` |
| `packages/rungic_ui/` | Rungic's design system for Flutter (tokens, components, icons), a mirror of Rungic's `desktop/design` |
| `gateway/` | The phone side: the gateway the computers pair with and talk to (Python, standard library only), its launchers, its user unit and its tests |
| `relay/` | The push relay between gateways and APNs/FCM (Swift, Vapor) |
| `docs/` | The protocol and the design: [123](docs/123-rungic-link.md) (pairing, connection, texts, calls, remote desktop), [125](docs/125-rungic-link-push.md) (pushes) |

## The gateway and Rungic

The gateway is what Rungic Link's apps pair with. It reaches the phone through Rungic's own
services. There are two setups:

- **A rooted phone with the Rungic image.** The gateway runs on the phone itself, and Rungic's
  supervisors start the services as root.
- **An ordinary Android phone without root (Rungic's gateway mode).** The gateway runs on another
  Linux computer, such as a home server. On the phone, Rungic's services run with the shell user's
  permissions (what `adb shell` gets), and the Rungic helper app starts them through the phone's own
  wireless debugging. The helper app connects out to the gateway and passes its traffic on to those
  services only. While the phone is plugged into the gateway's computer over USB, that connection
  goes through the cable (an `adb reverse` port); otherwise it goes over the network.

**Gateway mode is not in this repository yet.** The gateway here is the one that runs on the phone
itself; the gateway side of gateway mode is still on branches of the Rungic repository and is being
moved here.

What each kind of phone can do:

| | Rooted phone | Without root (gateway mode) |
|---|---|---|
| Texts: list, read, send | Yes | Yes |
| Calls: dial, answer, hang up, mute | Yes | Yes |
| Call sound on the paired device | Yes | Yes |
| Keypad tones (DTMF) during a call | Yes, sent as network signalling | Yes, played into the call's sound |
| Two calls at once (call waiting, dual SIM) | Yes | Neither call can be hung up, and a call can be answered only while it is the only one ringing |
| Android's screen: view and control | Yes | Yes |
| Files on the phone | Yes | Yes |
| Clipboard sync | Yes | Yes; after the phone unlocks it can take up to 30 s to catch up |
| Battery and device status | Yes | Yes |
| Linux-side extras: desktop boost, "show Linux" during a call, Linux microphone, camera and speaker | Yes | No |
| After the phone restarts | The services start by themselves | The services must be started again, by the helper app through wireless debugging |

Gateway mode was tested with an unrooted Moto X70 Air Pro (Android 17, SELinux enforcing) and a
Linux home server as the gateway; the rooted setup on a Moto G100 with the Rungic image.

The components the gateway uses are found where Rungic installs them: `rungic_platform_transport`
and `rungic_services` (texts, calls, device state and files from Android's services),
`cellular_audio` (call sound), `rungic-remote` (the Linux desktop's RDP host) and
`rungic-android-host` (Android's screen). Without root, `RUNGIC_SERVICES_TOKEN_FILE` in
`~/.config/rungic-link/environment` names the services' token (Rungic docs/126, not yet on
Rungic's main branch). The push relay's address and certificate pin come from the platform's
`/usr/share/rungic-link/push.json` or from `~/.config/rungic-link/config.json`.

Rungic builds its image package from a pinned commit of this repository (`gateway/install.sh`).

## Related projects

- [Rungic](https://github.com/kevinzhow/Rungic): the phone system the gateway runs on, and the source of its services.
- [RemoteSurfaceKit](https://github.com/kevinzhow/RemoteSurfaceKit): the RDP engine behind the remote desktop.
- [charcoal-flutter](https://github.com/kevinzhow/charcoal-flutter): the app shell's design system (`charcoal_ui`).
- [scrcpy](https://github.com/Genymobile/scrcpy): its server shows and controls Android's own screen.
- [Tailscale](https://tailscale.com): one way to reach the phone when it isn't on the same network.

## Development

The Flutter version is in `.fvmrc`.

```sh
(cd app && RUNGIC_SRC=<Rungic checkout> flutter test)
(cd packages/rungic_ui && RUNGIC_SRC=<Rungic checkout> flutter test)
RUNGIC_SRC=<Rungic checkout> python3 -m pytest -q gateway/tests
(cd relay && swift test)          # or: docker run --rm -v "$PWD/relay:/src" -w /src swift:6.2-noble swift test
```

Without `RUNGIC_SRC`, the tests that run Rungic's own code (its design system's QML and icons,
the platform transport, `rungic-android-host`'s control socket, `own-network`) are skipped. The app depends on
[RemoteSurfaceKit](https://github.com/kevinzhow/RemoteSurfaceKit) (`remote_surface_kit`, a git dependency in
`app/pubspec.yaml`). The native engine it loads is not public; builds without it (no `RUNGIC_RDP_NATIVE`) work, and
only the remote desktop and Android's screen are missing. macOS and iOS builds need a Mac
(`app/tool/build-macos.sh`, `app/tool/build-ios.sh`); Android: `app/tool/build-android.sh`.
