#!/bin/sh
# SPDX-License-Identifier: MIT
# Installs the phone gateway the way a platform package ships it:
#   gateway/install.sh DESTDIR [PREFIX=/usr]
# PREFIX/bin/rungic-link, rungic-link-client; PREFIX/lib/rungic-link/rungic_link/*.py (the launchers
# and the Agent app's pairing page look there); PREFIX/lib/systemd/user/rungic-link.service (not
# enabled: pairing a computer is opt-in). Python 3 standard library only, plus openssl at run time.
set -eu
dest=${1:?usage: install.sh DESTDIR [PREFIX]}
prefix=${2:-/usr}
here=$(cd "$(dirname "$0")" && pwd)
install -d "$dest$prefix/bin" "$dest$prefix/lib/rungic-link/rungic_link" "$dest$prefix/lib/systemd/user"
install -m755 "$here/bin/rungic-link" "$here/bin/rungic-link-client" "$dest$prefix/bin/"
install -m644 "$here"/rungic_link/*.py "$dest$prefix/lib/rungic-link/rungic_link/"
install -m644 "$here/systemd/rungic-link.service" "$dest$prefix/lib/systemd/user/"
