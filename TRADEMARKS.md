# The Rungic and Rungic Link names and picture

Rungic Link's code is under the MIT License ([LICENSE](LICENSE)). The MIT License is a copyright
license: it lets anyone use, copy, change and pass on the code. It gives no right to the project's
names and picture, and nothing in it is a license under trademark law: **the license grants no
rights to the names "Rungic" and "Rungic Link" or to the project's picture**.

The picture is the Rungic Link app icon, on every platform: the Android launcher icon
(`app/android/app/src/main/res/mipmap-*/ic_launcher*.png`, put together by
`app/android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml` and
`app/android/app/src/main/res/drawable/ic_launcher_background.xml`), and the iOS and macOS app icons
(`app/ios/Runner/Assets.xcassets/AppIcon.appiconset/`,
`app/macos/Runner/Assets.xcassets/AppIcon.appiconset/`). Rungic's own logo is reserved the same way.

## What you may do

- Say what your work is and where it comes from: "based on Rungic Link", "a fork of Rungic Link",
  "works with Rungic Link", "works with Rungic".
- Pass on the project's own releases unchanged, with their name and icon.
- Write about the project, review it, teach with it, and show its names and picture when you do.
- Keep the protocol names your work needs to talk to Rungic Link, such as the DNS-SD service type
  `_rungic-link._tcp`: they say what your work talks to, not who made it.

## What you may not do

- Put the names or the picture on a changed version: a fork, a build with other code, a repackaged
  app. Give it a name and an icon of its own.
- Use a name or a picture so close to Rungic's or Rungic Link's that people would take your work for
  the project's, or say or suggest that the project made, tested or endorses your work.
- Publish a changed version under the project's app ids: `com.rungic.link` on Android and macOS,
  `com.kevinzhow.rungiclink` on iOS. Android and the app stores take the id as the app's identity:
  a second app with the same id cannot sit beside the project's own, and people would take it for
  the project's.

## A fork, in practice

Change, before you publish anything built from changed code:

| What | Where |
| --- | --- |
| the app's name on Android | `android:label` in `app/android/app/src/main/AndroidManifest.xml`; `APP` and the texts that name the app in `app/android/app/src/main/kotlin/com/rungic/link/` (`Pure.kt`, `LinkNotifications.kt`, `TelecomCalls.kt`, `PushSeal.kt`) |
| the app's name on iOS | `CFBundleDisplayName` and `CFBundleName` in `app/ios/Runner/Info.plist`; `CFBundleDisplayName` in `app/ios/NotificationService/Info.plist`; the notification title in `app/ios/Runner/RungicLinkNative.swift` |
| the app's name on macOS | `PRODUCT_NAME` and `PRODUCT_COPYRIGHT` in `app/macos/Runner/Configs/AppInfo.xcconfig`; the menus and the window in `app/macos/Runner/Base.lproj/MainMenu.xib`; `title` in `app/macos/Runner/MainFlutterWindow.swift`; the menu bar item in `app/macos/Runner/RungicLinkNative.swift`; `Rungic Link.app` in `app/macos/Runner.xcodeproj/project.pbxproj`, `app/macos/Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme` and `app/tool/build-macos.sh` |
| the app's name everywhere | `title` in `app/lib/src/ui/app.dart`; the texts that name the app in `app/lib/src/ui/settings_page.dart`; the keychain item's label in `app/packages/rungic_link_native/darwin/rungic_link_native/Sources/rungic_link_native/Keychain.swift` |
| the Android application id | `applicationId` and `namespace` (`com.rungic.link`) in `app/android/app/build.gradle.kts`, and the Kotlin package `com.rungic.link` (`app/android/app/src/main/kotlin/com/rungic/link/`, `app/android/app/src/test/kotlin/com/rungic/link/`). `app/android/app/google-services.json` is the project's Firebase app for that id: replace it with your own |
| the iOS bundle ids | `PRODUCT_BUNDLE_IDENTIFIER` (`com.kevinzhow.rungiclink` and its `.notificationservice` and `.RunnerTests`) in `app/ios/Runner.xcodeproj/project.pbxproj`; the keychain groups in `app/ios/Runner/Runner.entitlements` and `app/ios/NotificationService/NotificationService.entitlements`; the keychain names made from them in `app/ios/Shared/PushSeal.swift` |
| the macOS bundle ids | `PRODUCT_BUNDLE_IDENTIFIER` (`com.rungic.link`) in `app/macos/Runner/Configs/AppInfo.xcconfig`, `com.rungic.rungicLinkDesktop.RunnerTests` in `app/macos/Runner.xcodeproj/project.pbxproj`; the keychain service `com.rungic.link` in `Keychain.swift` (above) |
| the icon | the files named above: `app/android/app/src/main/res/mipmap-*/`, `app/android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml`, `app/android/app/src/main/res/drawable/ic_launcher_background.xml`, `app/ios/Runner/Assets.xcassets/AppIcon.appiconset/`, `app/macos/Runner/Assets.xcassets/AppIcon.appiconset/`. This repository keeps only these generated files, no source drawing |
| the gateway's names | the commands `gateway/bin/rungic-link` and `gateway/bin/rungic-link-client` and the user unit `gateway/systemd/rungic-link.service`, installed under these names by `gateway/install.sh`; the name it announces on the network when the phone has none (`'Rungic'` in `gateway/rungic_link/discovery.py`); the reason it gives for keeping the screen on (`gateway/rungic_link/backends.py`) |
| the push relay's names | the notification title `smsTitle` in `relay/Sources/RungicPushRelay/Push.swift`; the package and program name `rungic-push-relay` in `relay/Package.swift` and `relay/Dockerfile` |

Questions about using the names or the picture: open an issue.

Android is a trademark of Google LLC; iOS, iPhone and macOS are trademarks of Apple Inc. Rungic and
Rungic Link are not affiliated with or endorsed by Google or Apple.
