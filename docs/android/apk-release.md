# Android — APK for direct installation

The fastest way to get the app onto Android devices without the Play Store:
GitHub Actions builds a signed release APK and attaches it to a GitHub Release.
On the phone, download the file and install it.

Workflow: `.github/workflows/app-release.yml` (**App Release**, Android `test` or
`release` with `apk` ticked), see [docs/app-release.md](../app-release.md).

## One-time: keystore and secrets

1. Create the keystore (on your machine, **never** in the repo —
   `android/.gitignore` refuses `*.jks` anyway):

   ```bash
   keytool -genkeypair -v -keystore vmflow-upload.jks -alias vmflow-upload \
     -keyalg RSA -keysize 4096 -validity 10000 -storetype PKCS12
   ```

   Use the same value for the store and the key password.

2. Repo → Settings → Secrets and variables → Actions → *New repository secret*:

   | Secret | Value |
   |---|---|
   | `ANDROID_KEYSTORE_BASE64` | `base64 < vmflow-upload.jks \| pbcopy` |
   | `ANDROID_KEYSTORE_PASSWORD` | the password |
   | `ANDROID_KEY_ALIAS` | `vmflow-upload` |
   | `ANDROID_KEY_PASSWORD` | the password |

   These are the same four secrets the Play pipeline needs
   (`play-console-setup.md`, section 6) — set them once, both use them.

3. **Keep the keystore and its password safe** (password manager plus a backup
   of the `.jks`). Android only installs an update over an app with the same
   signature. Lose the keystore and every APK already installed can only be
   replaced by uninstalling and reinstalling.

## Publishing an APK

Actions → **App Release** → *Run workflow* (branch `main`), lane `test` (the APK
becomes a pre-release) or `release`, `apk` ticked (the default).

The result is a release `android-apk-<version>-<build>` under the repo's
Releases with the file `VMflow-<version>-<build>.apk` and the same release notes
as the stores. It is never
marked "Latest", so the firmware releases keep that spot.

The repository is public, so the release — and the APK — can be downloaded by
anyone with the link. That is harmless (the app holds no secrets; the anon key
ships in every client by design, and everything needs a login), but it means a
release is publication.

## Installing on the phone

1. Download the APK in the browser and tap it.
2. Android asks once whether this source (browser / Files app) may install
   apps → allow.
3. Updates work the same way: install the newer APK over the old one; login and
   server choice are kept.

The package is `de.kerlhandel.app`, the same as the future Play package. A debug
build with that package installed from Android Studio is signed with the debug
key and must be uninstalled once before the release APK can go over it.

## APK and Play Store together

If the Play Store comes later, there is a trap: with the default Play App
Signing option, **Google** signs the store version with a key of its own. An
app installed from the store and a sideloaded APK then carry different
signatures and cannot update each other (only uninstall + reinstall).

To keep both interchangeable, when setting up Play App Signing
(`play-console-setup.md`, section 4) do **not** let Google create the key —
upload this keystore's key instead (*Use a different key → Export and upload a
key from Java keystore*, Google's PEPK tool). This keystore is then the app
signing key for both channels. If the plan is to move everyone to the store for
good, letting Google create the key is fine; switch each device to the store
version once.

## Build check

On pull requests that change the workflow, `proguard-rules.pro`, `build.gradle`
or the library versions, the workflow builds the minified (R8) release APK but
publishes nothing. Android Check only builds debug and would not notice a
missing keep rule. The APK is kept as the run artefact `vmflow-apk` for testing.
