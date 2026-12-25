# Working rules for this repository

These rules come from the maintainer, kevinzhow. They apply to every change, by people and by agents.
Where a rule names a date, that is when it was set; it still holds.

## Project philosophy

Rungic Link is part of Rungic. Read Rungic's
[Agent OS: Working together](https://github.com/kevinzhow/Rungic/blob/main/docs/philosophy.md). Design so that people can
take part in the work naturally: they see progress, understand why a choice was made, and can step in at any point and hand
the work back.

## One design on every platform

The client runs on macOS, iOS and Android. Every platform keeps the same interaction and the same design (2026-12-23).

- A difference between platforms is allowed only when the system forces it, and only after the maintainer approves it.
  Ask first and say why the system forces it; don't ship it and explain afterwards.
- Every change report lists the platform differences that remain.

## Connect only the way the user chose

The client connects to a phone only by the route and address the user chose: the local network, or the address they typed
(for example over a VPN such as Tailscale). It never switches routes by itself (2026-12-22, docs/123 §2). When the chosen route fails,
the phone shows as offline. It doesn't quietly try another route.

## Reuse first, ask before splitting

1. Extend what the project already has (modules, components, protocols, UI) instead of writing a parallel copy. This
   includes Rungic's own components, which the gateway uses (README, "The gateway and Rungic").
2. Before you split a path, duplicate logic or fork a component, ask the maintainer. Say why reuse does not work, what the
   split costs and how it would be merged back (2026-10-05).

## Research first, then read the project's own record

- Before adapting to a platform API or an upstream library, look at the upstream source, its recent versions and known
  issues. Don't go by a README or an old tutorial. Record the source, version, licence and why you chose it.
- Before building, deploying or debugging, read the parts of `docs/` (123 for the protocol, 125 for pushes), the tests and
  the notes that cover what you are about to touch.
- Write new failures, fixes and device evidence into the matching doc. Keep research results, offline tests and device
  checks apart, and label each as what it is.

## Protocol changes

The app (`app/`), the gateway (`gateway/`) and the push relay (`relay/`) share the protocol in docs/123 and docs/125. A
protocol change updates the doc and both ends in the same commit, with tests on both ends.

Rungic keeps no copy of this code. It takes `gateway/` and `services/` from a pinned commit of this repository: its
`packages/rungic-link/recipe.json` holds the commit and the hash of the whole tree. After a change to either that Rungic
should ship, update that recipe in Rungic.

## Tests and device checks

- Run the checks in the README's "Development" section before you push. A test that checks a feature says so in a
  `covers:` comment.
- Device checks must not change what the person using the phone or computer has set. If you can't read the state, report
  a failure; don't switch anything to find out.
- UI acceptance means using the app like a user does, on the real platform, with screenshots. A change to something people
  see comes with screenshots or a recording.

## This repository is public

- Never commit private network details. That covers internal host names, VPN or mesh addresses, home network addresses,
  machine names, internal paths and personal email addresses or phone numbers. Examples use the documentation ranges
  (192.0.2.0/24, 198.51.100.0/24, 203.0.113.0/24, 2001:db8::/32), `*.example` names and obviously fake numbers.
- Never commit keys, tokens, signing material, logs or captures that contain personal data. Screenshots go in only after
  you check them for privacy.
- Scan for secrets before every push.

## Licence and names

The code is under the MIT License ([LICENSE](LICENSE)). New source files start with an
`SPDX-License-Identifier: MIT` line. The names "Rungic" and "Rungic Link" and the app icon are not licensed. A fork renames them as described in
[TRADEMARKS.md](TRADEMARKS.md).
