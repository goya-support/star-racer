# The Android app

**Not offered since v1.0.0-rc.38**: at the user's word on 2026-12-04, "On ne propose plus le jeu
sur mobile" (asked, all of it: neither the app nor the browser on a phone). The APK is no longer
built on every push nor attached to releases, and the site no longer links to it; the code stays,
and the Build Android app workflow can still be started by hand. On a phone or a tablet the game's
page says it is played on a computer instead of loading ([Web build](web.md#not-on-phones)).

Since v1.0.0-rc.31 the game is also a native Android app, at the user's word on 2026-12-02 ("tu me
fais une appli Android du jeu stp, car je n'ai plus de pc pour quelques temps"; asked, they chose
the native game over a page wrapped in a WebView). It is the same Bevy client as the desktop
program, compiled for 64-bit ARM phones, with the touch interface the web page has on a phone
(docs/ui.md#on-a-touchscreen).

## How it is put together

- **The game is a library.** `client/src/lib.rs` holds the whole client and its `pub fn main()`;
  `client/src/main.rs`, the desktop program, only calls it. The web build is unchanged (the
  module is still the binary's).
- **`android/`** is a crate of its own, `project-racing-android`, a `cdylib` whose one function is
  `main`, marked `#[bevy_main]`: on Android that generates `android_main`, which Bevy's
  GameActivity glue calls once the activity has started, after handing Bevy the app's handle. Its
  dependencies are all behind `target_os = "android"`, so in `cargo build --workspace` on a desktop
  it is an empty library that costs nothing.
- **`android/app/`** is the Gradle project around it: `MainActivity`, a `GameActivity`
  (`androidx.games:games-activity` 4.4.0, the version `android-activity` 0.6 speaks) that loads
  `libproject_racing_android.so`, keeps the screen on and hides the system bars; the manifest
  (landscape either way round, the Internet, Android 8.0 or later since the sound goes through
  AAudio, OpenGL ES 3); the icon, the web page's 192-pixel one.

## What differs on Android

- **No command line**: every option has its default, and the touch interface is on
  (`settings::read`).
- **The identity and the preferences** live in the app's own files directory
  (`AndroidApp::internal_data_path`), which only the app reads and which goes when it is
  uninstalled (`IdentityStore::default_dir`).
- **The server** is the one named by `PROJECT_RACING_SERVER` at build time, as for the desktop
  program; the Build Android app workflow passes the `GAME_SERVER` variable.
- **No updater and no window icon**: `update.rs` (Velopack) and `window_icon.rs` are desktop
  only, the system drawing the app's icon and a new APK bringing a new version.
- **No gamepad yet**: gilrs has no Android backend, so a Bluetooth gamepad is not read; the touch
  controls are.

## Building

`./android/build.sh` builds `target/android/project-racing-android.apk`: `cargo ndk` builds the
library for `arm64-v8a` against API 26 in the `android` profile (release, stripped; no
link-time optimization, see `Cargo.toml`), into `android/app/src/main/jniLibs`, then Gradle 8.14 builds the APK
(`:app:assembleRelease`). It needs the `aarch64-linux-android` Rust target, `cargo-ndk`, an Android
SDK in `ANDROID_HOME` with an NDK, and Java 17 or later. The library is compressed in the APK
(`useLegacyPackaging`): stored as it is, the APK is three times the size to download (88 MB
against 31).

The **Build Android app** workflow (`.github/workflows/build-android.yml`) runs it on every push to
`main` and keeps the APK as the run's artifact; started by hand with a released tag, it also
attaches the APK to that release as `project-racing-android.apk`. From v1.0.0-rc.35 to v1.0.0-rc.37 the Release workflow called it too,
so every release carried the APK, which the site's download page linked to.

## Signing

An APK installs over the one before only if both are signed with the same key. The workflow signs
with the key in the `ANDROID_KEYSTORE_BASE64` secret (the keystore, in base64) and its password in
`ANDROID_KEYSTORE_PASSWORD`, alias `project-racing`; without them it signs with a debug key of its
own run, and an APK so signed has to be uninstalled before the next is installed. The keystore was
made on 2026-12-02 and given to the user; it is not in the repository.

## Not verified

Nothing has run on a phone, nor in an emulator (the machine it was built on has no KVM): the APK
is built and signed, and the library links. Whether the game starts, draws, sounds and connects on
a phone is for the user to say.
