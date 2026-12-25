#!/bin/bash
# SPDX-License-Identifier: MIT
# rungic-services.apk: the phone services (src/) and scrcpy's server, classes only. Rungic 助手 and the
# wired host put it on the phone and run it with CLASSPATH=<apk> app_process (services/Launcher.java);
# the Rungic image's supervisors start the same classes by name as root.
set -euo pipefail
task_root=$(cd "$(dirname "$0")" && pwd)
# SDK locations differ per machine; override with RUNGIC_ANDROID_BUILD_TOOLS / RUNGIC_ANDROID_JAR.
task_sdk=${ANDROID_HOME:-$HOME/android-sdk}
task_bt=${RUNGIC_ANDROID_BUILD_TOOLS:-}
[ -n "$task_bt" ] || for task_bt in "$HOME/moto-android-sdk/android-16" $(ls -d "$task_sdk"/build-tools/* 2>/dev/null | sort -V -r); do [ -x "$task_bt/aapt2" ] && break; done
task_jar=${RUNGIC_ANDROID_JAR:-}
[ -n "$task_jar" ] || for task_jar in "$HOME/moto-android-sdk/android-36/android.jar" "$task_sdk/platforms/android-36/android.jar"; do [ -f "$task_jar" ] && break; done
task_out=${RUNGIC_SERVICES_OUT:-$task_root/.build}
mkdir -p "$task_out"
task_out=$(cd "$task_out" && pwd)
# Built afresh each time; only scrcpy's fetched commit (scrcpy-server.git) is kept.
task_build=$task_out/apk-build
rm -rf "$task_build"
mkdir -p "$task_build/classes" "$task_build/dex"
cd "$task_root"
# No resources: the manifest only.
"$task_bt/aapt2" link -o "$task_build/resources.apk" -I "$task_jar" --manifest AndroidManifest.xml
mapfile -t task_sources < <(find src -name '*.java')
# stubs: declarations of system APIs the SDK's android.jar leaves out, for javac only (-implicit:none).
javac -encoding UTF-8 -source 8 -target 8 -classpath "$task_jar" -sourcepath stubs -implicit:none -d "$task_build/classes" "${task_sources[@]}"
mapfile -t task_classes < <(find "$task_build/classes" -name '*.class')
"$task_bt/d8" --lib "$task_jar" --min-api 30 --output "$task_build/dex" "${task_classes[@]}"
# scrcpy's server (scrcpy-server/, Rungic docs/124) as one more dex of the APK: the device backend runs
# it as Android shell with CLASSPATH=<this APK>, and app_process loads every classesN.dex. Built as
# upstream's server/build_without_gradle.sh does, against the APK's android.jar.
task_scrcpy=$task_build/scrcpy-server
task_recipe=$task_root/scrcpy-server/recipe.json
task_field() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$task_recipe" "$1"; }
task_scrcpy_git=$(task_field git)
task_scrcpy_commit=$(task_field commit)
task_scrcpy_subdir=$(task_field subdir)
task_scrcpy_tree=$(task_field tree)
task_scrcpy_version=$(task_field version)
# The recipe's commit, its subdir checked against the recipe's tree hash, then the patches of
# debian/patches/series in order, -p1 in that subdir: what Rungic's `tools/pq.py source` does.
task_repo=$task_out/scrcpy-server.git
[ -d "$task_repo" ] || git init -q --bare "$task_repo"
git -C "$task_repo" cat-file -e "$task_scrcpy_commit^{commit}" 2>/dev/null \
    || git -C "$task_repo" fetch -q --depth=1 "$task_scrcpy_git" "$task_scrcpy_commit"
task_scrcpy_have=$(git -C "$task_repo" rev-parse "$task_scrcpy_commit:$task_scrcpy_subdir")
if [ "$task_scrcpy_have" != "$task_scrcpy_tree" ]; then
    echo "scrcpy-server: commit $task_scrcpy_commit has tree $task_scrcpy_have, recipe says $task_scrcpy_tree" >&2
    exit 1
fi
mkdir -p "$task_scrcpy/source"
git -C "$task_repo" archive --format=tar "$task_scrcpy_commit:$task_scrcpy_subdir" | tar -x -C "$task_scrcpy/source"
mapfile -t task_patches < <(grep -v '^[[:space:]]*\(#\|$\)' "$task_root/scrcpy-server/debian/patches/series")
for task_patch in "${task_patches[@]}"; do
    patch -s -N -p1 -d "$task_scrcpy/source" -i "$task_root/scrcpy-server/debian/patches/$task_patch"
done
mkdir -p "$task_scrcpy/gen/com/genymobile/scrcpy" "$task_scrcpy/classes" "$task_scrcpy/dex"
task_aidl=${RUNGIC_ANDROID_AIDL:-$(dirname "$task_jar")/framework.aidl}
[ -f "$task_aidl" ] || { echo "no framework.aidl beside $task_jar (RUNGIC_ANDROID_AIDL)" >&2; exit 1; }
printf 'package com.genymobile.scrcpy;\n\npublic final class BuildConfig {\n  public static final boolean DEBUG = false;\n  public static final String VERSION_NAME = "%s";\n}\n' \
    "$task_scrcpy_version" > "$task_scrcpy/gen/com/genymobile/scrcpy/BuildConfig.java"
(cd "$task_scrcpy/source/src/main/aidl" &&
    "$task_bt/aidl" -o"$task_scrcpy/gen" -I. android/content/IOnPrimaryClipChangedListener.aidl &&
    "$task_bt/aidl" -o"$task_scrcpy/gen" -I. -p "$task_aidl" android/view/IDisplayWindowListener.aidl)
mapfile -t task_scrcpy_sources < <(find "$task_scrcpy/source/src/main/java" "$task_scrcpy/gen" -name '*.java')
javac -encoding UTF-8 -source 8 -target 8 -nowarn -bootclasspath "$task_jar" -cp "$task_bt/core-lambda-stubs.jar" -d "$task_scrcpy/classes" "${task_scrcpy_sources[@]}" 2>&1 \
    | { grep -v '^warning: \[options\]\|^Note: \|^[0-9]* warnings*$' || true; }
mapfile -t task_scrcpy_classes < <(find "$task_scrcpy/classes" -name '*.class')
"$task_bt/d8" --lib "$task_jar" --min-api 30 --output "$task_scrcpy/dex" "${task_scrcpy_classes[@]}"
task_dexes=$(ls "$task_build/dex"/classes*.dex | wc -l)
mv "$task_scrcpy/dex/classes.dex" "$task_build/dex/classes$((task_dexes + 1)).dex"
cp "$task_root/scrcpy-server/LICENSE" "$task_build/scrcpy-server-LICENSE.txt"
cp "$task_build/resources.apk" "$task_build/unsigned.apk"
(cd "$task_build/dex" && zip -q "$task_build/unsigned.apk" classes*.dex)
(cd "$task_build" && zip -q "$task_build/unsigned.apk" scrcpy-server-LICENSE.txt)
# Unsigned: nothing installs it; it is only put on CLASSPATH, checked by its SHA-256.
"$task_bt/zipalign" -f 4 "$task_build/unsigned.apk" "$task_out/rungic-services.apk"
echo "$task_out/rungic-services.apk"
