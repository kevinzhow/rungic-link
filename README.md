# Rungic Link

Rungic Link pairs a computer or another phone with a Rungic phone: texts, calls (with the call's
sound on the paired device), remote desktop and Android's own screen, on the local network or over
Tailscale, plus pushes while the app is away.

| Path | What |
|---|---|
| `app/` | The Flutter client for macOS, iOS and Android (`rungic_link_desktop`), with its Swift package `app/packages/rungic_link_native` |
| `packages/rungic_ui/` | Rungic's design system for Flutter (tokens, components, icons), a mirror of Rungic's `desktop/design` |
| `gateway/` | The phone side: the gateway the computers pair with and talk to (Python, standard library only), its launchers, its user unit and its tests |
| `relay/` | The push relay between gateways and APNs/FCM (Swift, Vapor) |
| `docs/` | The protocol and the design: [123](docs/123-rungic-link.md) (pairing, connection, texts, calls, remote desktop), [125](docs/125-rungic-link-push.md) (pushes) |

## The gateway and Rungic

The gateway runs on the phone. It reaches the phone through Rungic's own components, found where
the Rungic image installs them: `rungic_platform_transport` and `rungic_services` (texts, calls,
device state and files from Android's services, with or without root), `cellular_audio` (call
sound), `rungic-remote` (the Linux desktop's RDP host) and `rungic-android-host` (Android's screen).
On a phone without root, `RUNGIC_SERVICES_TOKEN_FILE` in `~/.config/rungic-link/environment` names
the services' token (Rungic docs/126). The push relay's address and certificate pin come from the
platform's `/usr/share/rungic-link/push.json` or from `~/.config/rungic-link/config.json`.

Rungic builds its image package from a pinned commit of this repository (`gateway/install.sh`).

## Development

The Flutter version is in `.fvmrc`.

```sh
(cd app && RUNGIC_SRC=<Rungic checkout> flutter test)
(cd packages/rungic_ui && RUNGIC_SRC=<Rungic checkout> flutter test)
RUNGIC_SRC=<Rungic checkout> python3 -m pytest -q gateway/tests
(cd relay && swift test)          # or: docker run --rm -v "$PWD/relay:/src" -w /src swift:6.2-noble swift test
```

Without `RUNGIC_SRC`, the tests that run Rungic's own code (its design system's QML and icons,
the platform transport, `rungic-android-host`'s control socket, `own-network`) are skipped. The app depends on RemoteSurface's
`remote_surface_kit` (a git dependency in `app/pubspec.yaml`). macOS and iOS builds need a Mac
(`app/tool/build-macos.sh`, `app/tool/build-ios.sh`); Android: `app/tool/build-android.sh`.
