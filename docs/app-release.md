# Releasing the apps (iOS + Android)

One workflow ships both mobile apps: GitHub → Actions → **App Release** →
*Run workflow* (branch `main`). It replaces the former `iOS Release`,
`Android Release` and `Android APK` workflows.

| Input | Meaning |
|---|---|
| `platform` | `both` (default), `ios` or `android` |
| `lane` | what to do, see below |
| `notes` | `auto` = release notes from the commits since the last release, `keep` = the committed files |
| `notes_since` | optional git ref the notes are generated against |
| `apk` | Android `test`/`release`: also publish the APK as a GitHub Release (default on) |
| `ios_runner` | `github` (default) or `mac` = the self-hosted Mac ([docs/ios/self-hosted-mac-runner.md](ios/self-hosted-mac-runner.md)) |
| `rollout` | Android `release`/`promote`: staged rollout fraction, e.g. `0.2` |

| `lane` | iOS | Android |
|---|---|---|
| `test` | build → TestFlight | build → Play closed test (`alpha`) + APK pre-release |
| `release` | build → App Store review, auto-release when approved | build → Play production + listing + APK release |
| `metadata` | listing texts + screenshots | listing texts + screenshots |
| `notes` | preview the notes in the run summary, nothing uploaded | same |
| `ios-submit` | submit the build already in App Store Connect (no build) | – |
| `ios-screenshots` | regenerate the App Store screenshots | – |
| `android-promote` | – | move the closed-test build to production without rebuilding |

The usual case is `platform: both`, `lane: test` for a test version and
`lane: release` for a store release. One app failing does not stop the other;
each one is tagged only when its upload went through.

> Android `release`/`android-promote` only work once Play has granted the
> personal account "Buchwerk.dev" production access (closed test with 12
> testers for 14 days, [docs/android/play-console-setup.md](android/play-console-setup.md) section 7).
> Until then use `test` for Android.

## Same version, same build, same notes

The `prepare` job decides once and hands the result to both apps:

- **Version**: `app-version.txt` (repository root, bumped by hand) plus the
  build date in Berlin time, e.g. `1.0.261228`. iOS `CFBundleShortVersionString`
  and Android `versionName`.
- **Build number**: `yyMMdd × 100 +` the day's commit count, e.g. `26122803`,
  raised past every build number already tagged so a second run on the same
  commit gets a new one. iOS `CFBundleVersion` and Android `versionCode`.
  Both are passed as `VMFLOW_VERSION` / `VMFLOW_BUILD`; the iOS prebuild
  scripts and `android/app/build.gradle` use them and fall back to their old
  local derivation when they are absent.
- **Release notes**: `scripts/app_release_notes.rb` reads the commits under
  `ios/` and `android/` since the older of the two last release tags and
  writes the same bullets for both stores
  (`ios/fastlane/metadata/<locale>/release_notes.txt`,
  `android/fastlane/metadata/android/<locale>/changelogs/default.txt`). Play
  allows only 500 characters, so a long list is cut there with "…and N more";
  the App Store gets up to 4000. Authoring rules (`Release-Note-DE:`,
  `Release-Note: skip`) are in [docs/ios/release-notes.md](ios/release-notes.md).
  Preview locally: `ruby scripts/app_release_notes.rb --print`.

## Tags

| Tag | Meaning |
|---|---|
| `ios-v<version>-<build>` | submitted for App Store review |
| `android-v<version>-<build>` | released to Play production |
| `ios-build-…` / `android-build-…` | TestFlight / closed test only |
| `android-apk-<version>-<build>` | GitHub Release with the APK |

Only the `-v` tags anchor the next release notes, so commits of a test build
still appear in the next store release. After a `release` the generated notes
are committed back (`chore(apps): …`), so a later `metadata` run keeps them.

## Secrets

iOS: `APP_STORE_CONNECT_KEY_ID`, `APP_STORE_CONNECT_ISSUER_ID`,
`APP_STORE_CONNECT_KEY_P8`, `MATCH_PASSWORD`, `MATCH_SSH_PRIVATE_KEY`
([docs/ios/app-store-connect-setup.md](ios/app-store-connect-setup.md)).
Android: `PLAY_JSON_KEY_BASE64`, `ANDROID_KEYSTORE_BASE64`,
`ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`,
`FIREBASE_API_KEY` ([docs/android/play-console-setup.md](android/play-console-setup.md)).

Uploads happen only from CI: a local upload burns a build number CI cannot
reuse.
