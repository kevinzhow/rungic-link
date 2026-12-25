#!/bin/sh
# SPDX-License-Identifier: MIT
# The services' plain-Java tests (tests/), run as Rungic's tools/run-tests.sh runs them: javac and java,
# no Android. Exits 1 when any test fails.
set -u
root=$(cd "$(dirname "$0")" && pwd)
cd "$root"
failed=

java_out=${RUNGIC_SERVICES_OUT:-$root/.build}/tests-java
rm -rf "$java_out"
mkdir -p "$java_out/tmp"
if javac -encoding UTF-8 -d "$java_out" src/com/rungic/plasma/MirrorRefreshRestore.java \
        src/com/rungic/telephony/JitterBuffer.java \
        src/com/rungic/plasma/SharedPaths.java \
        src/com/rungic/plasma/ApkWatch.java \
        src/com/rungic/plasma/DisplayPower.java \
        src/com/rungic/services/ServiceMode.java \
        src/com/rungic/services/Restarts.java \
        src/com/rungic/services/Token.java \
        src/com/rungic/telephony/CallSlots.java \
        src/com/rungic/telephony/Dtmf.java \
        src/com/rungic/telephony/ToneGate.java \
        src/com/rungic/plasma/BatteryDump.java \
        tests/*.java; then
    java -cp "$java_out" com.rungic.plasma.MirrorRefreshRestoreTest "$java_out/tmp" || failed="$failed MirrorRefreshRestoreTest"
    java -cp "$java_out" com.rungic.telephony.JitterBufferTest || failed="$failed JitterBufferTest"
    java -cp "$java_out" com.rungic.plasma.SharedPathsTest "$java_out/tmp" || failed="$failed SharedPathsTest"
    java -cp "$java_out" com.rungic.plasma.ApkWatchTest "$java_out/tmp" || failed="$failed ApkWatchTest"
    java -cp "$java_out" com.rungic.plasma.DisplayPowerTest || failed="$failed DisplayPowerTest"
    java -cp "$java_out" com.rungic.services.ServiceModeTest || failed="$failed ServiceModeTest"
    java -cp "$java_out" com.rungic.services.RestartsTest || failed="$failed RestartsTest"
    java -cp "$java_out" com.rungic.services.TokenTest || failed="$failed TokenTest"
    java -cp "$java_out" com.rungic.telephony.CallSlotsTest || failed="$failed CallSlotsTest"
    java -cp "$java_out" com.rungic.telephony.DtmfTest || failed="$failed DtmfTest"
    java -cp "$java_out" com.rungic.telephony.ToneGateTest || failed="$failed ToneGateTest"
    java -cp "$java_out" com.rungic.plasma.BatteryDumpTest || failed="$failed BatteryDumpTest"
else
    failed="$failed javac"
fi

if [ -n "$failed" ]; then
    echo "FAILED:$failed"
    exit 1
fi
echo 'All services tests passed'
