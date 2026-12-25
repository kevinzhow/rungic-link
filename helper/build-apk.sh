#!/bin/bash
# SPDX-License-Identifier: MIT
# Rungic 助手's release APK, carrying the services APK as assets/rungic-services.apk: the one given, or
# one built by services/build-apk.sh. Checks that the asset is that APK (SHA-256) and prints the helper
# APK's path. CI's job "helper" runs it. Needs flutter on PATH and the Android SDK.
#   helper/build-apk.sh [SERVICES_APK]
set -euo pipefail
helper=$(cd "$(dirname "$0")" && pwd)
if [ $# -ge 1 ]; then
    services_apk=$(realpath "$1")
else
    services_apk=$("$helper/../services/build-apk.sh" | tail -n 1)
fi
cd "$helper"
flutter build apk --release -Prungic.servicesApk="$services_apk"
apk=$helper/build/app/outputs/flutter-apk/app-release.apk
want=$(sha256sum < "$services_apk")
have=$(unzip -p "$apk" assets/rungic-services.apk | sha256sum) || have=none
if [ "$have" != "$want" ]; then
    echo "$apk: assets/rungic-services.apk is not $services_apk (sha256 ${have%% *}, want ${want%% *})" >&2
    exit 1
fi
echo "$apk"
