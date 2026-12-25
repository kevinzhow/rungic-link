#!/bin/sh
# SPDX-License-Identifier: MIT
# Installs the phone gateway the way a platform package ships it:
#   gateway/install.sh DESTDIR [PREFIX=/usr]
# PREFIX/bin/rungic-link, rungic-link-client; PREFIX/lib/rungic-link/rungic_link/*.py;
# PREFIX/lib/rungic-link/platform/: the phone's clients the gateway loads from there first
# (rungic_platform_transport, rungic_services, cellular_audio) and rungic-android-host, all copied from
# Rungic; PREFIX/lib/systemd/user/rungic-link.service (not enabled: pairing a computer is opt-in). The
# launchers and the unit expect PREFIX=/usr: they look in /usr/lib/rungic-link and run
# /usr/bin/rungic-link. The Agent app's pairing page (Rungic's LinkPairPage.qml) also looks in
# /usr/lib/rungic-link. Python 3 standard library, plus openssl at run time and, if it is there,
# python3-dbus (it keeps the phone's screen on while a computer views its desktop).
set -eu
dest=${1:?usage: install.sh DESTDIR [PREFIX]}
prefix=${2:-/usr}
here=$(cd "$(dirname "$0")" && pwd)
install -d "$dest$prefix/bin" "$dest$prefix/lib/rungic-link/rungic_link" "$dest$prefix/lib/rungic-link/platform" \
    "$dest$prefix/lib/systemd/user"
install -m755 "$here/bin/rungic-link" "$here/bin/rungic-link-client" "$dest$prefix/bin/"
install -m644 "$here"/rungic_link/*.py "$dest$prefix/lib/rungic-link/rungic_link/"
install -m644 "$here"/platform/*.py "$dest$prefix/lib/rungic-link/platform/"
install -m755 "$here/platform/rungic-android-host" "$dest$prefix/lib/rungic-link/platform/"
install -m644 "$here/systemd/rungic-link.service" "$dest$prefix/lib/systemd/user/"
