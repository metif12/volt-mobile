# Volt for Android and iOS

<p align="center">
  <img src="docs/android-list.png" width="270" alt="Volt for Android: the direct message list">
  <img src="docs/android-chat.png" width="270" alt="Volt for Android: an end-to-end encrypted conversation">
</p>

One [ui](https://github.com/vlang/ui) code base, in `app/`, builds both
apps. Android mounts the shared views as platform widgets, and iOS uses ui’s
UIKit backend. The same code runs on the desktop in a phone-sized window,
which is the quickest way to work on it:

```sh
v -enable-globals run app                                # ui's native macOS backend
v -enable-globals -d ui_custom_rendering run app         # ui’s custom renderer
v -enable-globals -d volt_dev run app                    # against http://localhost:8077
v -enable-globals test app                               # crypto and app logic tests
```

ui must be linked into `~/.vmodules/ui`.

The server and web client live in the
[volt.im](https://github.com/vlang/volt.im) repository. Android builds and
releases read the chat emotes, the video codec script and the nginx download
routes from a checkout of it: `VOLT_SERVER_DIR`, or `../volt.im` next to this
repository. The call screen embeds a copy of the web client's
`static/voice_call.js` as `app/voice_call.js`; run
`scripts/sync-server-files.sh` after it changes there. `./deployapk.sh` refuses
to release while the copy differs from the server's `master`.

## What it does

- Sign in with username and password (`POST /api/auth`), or the separate
  encryption key when the account uses one.
- Direct messages and server channels, unread counts, online state. Pull
  down on the conversation, server or channel list to reload it.
- Search chat history from the chat header and tap a result to open the
  original message. Volt decrypts encrypted history on the device.
- On Android, **Settings → Use nice emoji** draws emoji in messages,
  reactions and the composer with Volt's emoji pack instead of the device
  font. Turning it on downloads the pack (about 10 MB) from
  `app.volt.im/static/emoji/` once; turning it off deletes it. Emoji the pack
  lacks use the system font. `scripts/build-nice-emoji.sh` builds the pack
  from a zip of PNGs named by code point. A new pack needs a new file name and
  its size and SHA-256 in `VoltEmoji.java`.
- Custom sticker packs, shared with the web client. Messages show pack
  stickers (`<s:name:id>`), with images cached in `stickers/` in the data
  directory. The composer's sticker picker lists installed packs above the
  built-in emotes, and typed `:shortcodes:` of installed stickers are sent as
  stickers. **Sticker packs** (in Settings and the picker) creates packs, adds
  stickers from photos (PNG, at most 512 px and 512 KB), deletes stickers and
  packs, adds a shared pack by its link or number, and imports a Telegram
  sticker set from its t.me/addstickers link. Tapping a sticker in a
  message opens its pack, where it can be added.
- Settings → Appearance shares the chat wallpaper, color, and bubble
  transparency with the web UI.
- **Web workspace** on the conversation list opens the full Volt web UI using
  the device’s browser session. Sign in there if that session needs it.
- End-to-end encrypted direct messages and Saved Messages compatible with the web client
  (`static/volt.js`, `static/chat.js` in volt.im): PBKDF2-SHA256 unlocks the account's
  RSA-OAEP key, which unwraps each chat's AES-256-GCM key. New messages and
  attachments in channels and group chats use plaintext. Older encrypted
  messages still use their original keys.
- Live messages over the WebSocket, history paging, sending.
- Sent messages show at once with a clock and go out one at a time, with a
  `client_id` so a repeated send is stored once. One check once the server has
  a message, two once another member of a DM or group chat has read it
  (`POST /api/chats/:id/read`, `GET /api/chats/:id/reads` and the socket's
  `read` events). A failed message retries on tap.
- Images in the transcript (`volt:file:v1:` messages; other files show their
  name). Each is downloaded once, decrypted and kept in `images/` in the data
  directory, readable only by the app, and shown from there. Images pasted
  or selected in a DM or group chat are ephemeral: the server erases them once every
  member's device has acknowledged its copy, which the app does after
  showing one (`POST /api/chats/:id/files/:file/seen`), once per image.
- Paste images with Cmd+V (Ctrl+V) in a chat, or with the **Image** button
  (**Paste** on Android) when the clipboard holds an image. The limit is 4 MB.
- On Android, open a downloaded MP3 in Telegram and select **Share File** →
  **Volt**. Volt opens **Music** and imports the track into your local library.
  The limit is 20 MiB per track.
- **Music → Import Telegram channel** on Android imports the music in a channel's
  history. Sign in with your Telegram phone number, then select a channel or
  paste its link. Volt connects directly to Telegram and saves the tracks on
  this device. A repeat import skips files already saved.
- In an empty mobile composer, tap the microphone to switch to video circles.
  Tap the camera to switch back to voice. Hold to record, release to send,
  slide left to cancel, or slide up for hands-free recording.
  **Settings → Camera in Video Messages** defaults to **Ask**. Choose a
  camera for each hands-free clip or save **Rear** or **Front** on this device.
  **Zoom Slider** shows the zoom controls. **Static Zoom** keeps your selected
  zoom after you lift your finger. You can pause or switch cameras while recording.
  At one minute the recording pauses for you to send or cancel.
  Circles play silently in chat. Tap to restart with sound, then tap again
  to pause or resume.
- On Android and iOS, use the composer picker to send a photo or video.
  Preview and trim the clip. Use **Crop** to adjust the frame, then set
  **Resolution** to **Auto** or cap the longest edge at 720, 480, or 320 pixels.
  Volt compresses the selected clip (up to two minutes) to an MP4 up to 20 MiB
  on Android. On iOS, source videos can be up to 128 MiB and compressed clips
  can be up to 4 MiB.
  Download a video once to keep a local copy and
  play it. In a private chat, downloading and saving the last participant’s
  copy immediately removes the server copy.
  Android verifies and caches the web client's WebAssembly encoder on first
  use. The first video preparation needs an internet connection for the download
  (about 32 MB).
- On Android and iOS, tap **Call** in a direct message and choose a voice
  or video call. Both people can use their cameras at the same time. Use
  **Start video** or **Stop video** to control your own camera. Volt uses
  the front camera and asks for microphone and camera access as needed.
  On Android, calls continue when you go Home or switch apps. Tap the ongoing
  call notification to return to Volt. Tap an incoming call notification to
  open Volt and answer. On iOS, keep Volt open while talking.
- Notifications on Android: direct messages, group chats, and community
  channel messages that mention you (`@name`), for any chat not on screen.
  Tapping one opens its chat; opening a chat clears its notification.

The session file keeps the token and the PBKDF2-derived wrap key, never the
password, so the app reopens without the slow derivation.

## Layout

| Path | What |
| --- | --- |
| `app/main.v`, `app/app.v`, `app/views.v` | Screens, state and actions, shared by both apps |
| `app/files.v`, `app/images.v` | Attachments: manifests, local image copies, downloads, acknowledgements, sending images |
| `app/api.v` | REST/WebSocket protocol |
| `app/e2ee.v`, `app/e2ee.h` | Encryption over mbedtls |
| `app/transport_default.v` | Android/desktop: `net.http` and `net.websocket`, verifying `app/isrg_roots.pem` |
| `app/transport_ios.v`, `app/transport_ios.h` | iOS: NSURLSession, since V's `net` does not build for iOS |
| `app/notify.v` | Which live messages notify, decided on the socket thread |
| `app/platform*.v/h` | Data directory, keyboard, Back, clipboard images, photo picker and notifications |
| `android/` | Native widgets in `VoltViews`, activity, connection service and vab packaging |
| `ios/` | Build script, Info.plist, launch screen, icon, Xcode project for signing |

## Android

Needs V, [vab](https://github.com/vlang/vab) (`v install vab && v ~/.vmodules/vab`),
CMake, JDK 17, Node.js with npm, and the Android SDK with an NDK (Android Studio's SDK is found
automatically). Release builds also need `cwebp` from libwebp.

Android transcribes English and Russian voice messages on-device and
automatically selects the spoken language. On supported 64-bit devices, tapping
**Transcribe** offers a one-time download of Whisper Medium (about 540 MB from
GitHub). Volt verifies the download and saves the model for future transcriptions.
Android transcription requires at least 3 GiB of system memory.

```sh
android/build.sh            # build/volt.apk, arm64-v8a + x86_64
android/build.sh release    # build/volt-release.apk, ARM64 and ARMv7
android/build.sh release-universal # build/volt-release-universal.apk, also x86_64
android/build.sh run        # install and launch on a connected device
```

The APK is signed with vab's debug key. Android 7.0 (API 24) or newer.
Release builds use `-prod`, optimize native code for size, and package smaller
copies of the chat emotes. The ARM APK uses 128-pixel-wide emotes and the
universal APK uses 256-pixel-wide emotes. Both builds recompress the archive
before signing. Builds and publishing enforce a 5 MB limit for both APKs.

To enable Telegram channel import, set `TELEGRAM_API_ID` and `TELEGRAM_API_HASH`
in the Android build environment to the
[credentials issued to Volt](https://core.telegram.org/api/obtaining_api_id).
The build packages the credentials in the APK. Leave both values empty to
build an APK with Telegram channel import disabled.

Volt checks for updates when opened. If a newer APK is available, tap
**Update** to download it and follow Android's prompts. Android 8 and later
may ask you to allow installs from Volt the first time.

From the repository root, sign in to GitHub CLI and run `./deployapk.sh` for
a public release. It builds from integrated `master`, increasing the version
code and patch version in the build checkout if needed, and updates the shared
APKs at `android/build/volt-release.apk` and
`android/build/volt-release-universal.apk`. To publish an already built
pair, run `./deployapk.sh --apk android/build/volt-release.apk`. The
script looks for the universal APK alongside it, or accepts its path with
`--universal-apk FILE`. For APKs that include Telegram channel import, keep the
generated `telegram-music.js` alongside the ARM APK when publishing. Volt
downloads and verifies this release asset when the importer is first opened.
Either command accepts release notes as its final argument.

Publishing requires the same signing certificate as the previous release. The
script publishes both APKs with one version code and installs the nginx download
routes on the deployment host when needed. It checks `/apk` and
`/apk-universal` on both `volt.im` and `app.volt.im` and verifies the
published version at `https://app.volt.im/apk-version`.
The app selects the download that matches the device's preferred architecture.

Android uses the system editor, input method, scrolling and accessibility tree.
The activity renders the visible view tree when state changes or the user
scrolls. The activity and connection service both use VGC, with Volt’s
shared-library data scanned as collector roots.

While signed in, Volt's foreground connection service owns the WebSocket and
sends presence heartbeats. It runs in a separate process, so going Home or
swiping Volt out of Recents leaves the connection active. Android can restart
the service after process death or a reboot. Signing out stops it.

Android 13+ requires notification permission for incoming call and message
alerts. The **Incoming calls** and **Background connection** channels are in
**Settings → Notifications**. Volt uses its own socket for delivery. For
locked-screen availability during Doze, open **Settings → Battery optimization**
and exempt Volt from optimization. This uses more battery. Android stops the
connection if you force-stop Volt.

## iOS

Needs Xcode with the iOS SDKs.

```sh
ios/build.sh run          # simulator
ios/build.sh run-device   # USB iPhone, signed with your Apple Development identity
ios/build.sh catalyst     # the same UIKit app on this Mac (macOS SDK only)
```

`VOLT_DEV=1` uses localhost (simulator and Catalyst). For a device, open
`ios/xcode/VoltIOSClient.xcodeproj`, choose your team under Signing &
Capabilities and run it once: Xcode registers the iPhone and creates the
development profile `build.sh` signs against. The project builds the same app;
its script phase runs `build.sh xcode` and links the resulting `libvolt.a`.

The app adopts the UIScene life cycle, which apps built with current SDKs need
to launch. V does not link its garbage collector for iOS, so the iOS build runs
without one, as the earlier UIKit client did.

## License

Copyright (c) 2026 Alexander Medvednikov. Licensed under the GNU General
Public License version 3; see `LICENSE`.
