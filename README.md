# Butter Streamer

A native encoder and stream client for live internet radio. Version 0.2.4. It puts a microphone, an audio interface, system audio, or (on macOS) one application's audio on an Icecast, Shoutcast, or AzuraCast live-DJ harbor. On the same Mac it can go live and drop when OBS Studio starts and stops streaming. It pushes song metadata in from the window, a watched text file, a small local HTTP API, or Now Playing on the Mac.

The macOS app targets macOS 13 and later. The same SwiftUI screens target iPhone and iPad on iOS 16 and later. The streaming engine is a Swift package, `StreamingCore`, and that package builds and tests on Linux.

BUTT ([broadcast using this tool](https://danielnoethen.de/butt/)) is the feature reference. Its code is GPL and is not copied here.

## Easy install
1. **Download** the [latest Butter Streamer DMG](https://github.com/simcodallas/Butter-Streamer/releases/latest) and open it.
2. **Drag ButterStreamer onto Applications**, then open Butter Streamer from your Applications folder.
3. **If macOS warns you the first time**, dismiss the warning and go to **System Settings → Privacy & Security**. Scroll down and click **Open Anyway** next to ButterStreamer. The app is self-signed, not signed with an Apple Developer ID or notarized, so macOS still shows this warning.
4. **Follow the setup checklist** to allow Screen & System Audio Recording. **After you allow it, click Quit & Reopen.** Until Butter is quit and reopened, the app list stays empty and the meters stay at -120. You can return to the checklist from the **Help** menu or from the Audio and OBS pages.
5. **Load the Rocket Radio preset** with **Use Rocket Radio preset** in the checklist, or go to **Presets → Rocket Radio → Load**. If someone sent you a preset, click **Import preset…**, double-click the file, or drag it onto the app. Then enter your DJ password and click **Save to Keychain**.

## Download and first run (Mac)

1. Download `ButterStreamer-macOS.dmg` (or `ButterStreamer-macOS.zip`) from the [latest release](https://github.com/simcodallas/Butter-Streamer/releases/latest).
2. DMG: open it and drag **ButterStreamer** onto **Applications**. Zip: double-click it and move `ButterStreamer.app` to `/Applications`.
3. The app is **self-signed, not notarized**, so macOS blocks the first launch with "Apple could not verify…" or "unidentified developer". Open it once in one of these ways:
   - In Finder, **right-click (or Control-click) ButterStreamer → Open**, then click **Open** in the dialog. (macOS 13–14.)
   - Or try to open it normally, then go to **System Settings → Privacy & Security**, scroll to the message about ButterStreamer, click **Open Anyway**, confirm with your password, and click **Open**. On macOS 15 and later this is the only way.
   - Terminal alternative: `xattr -dr com.apple.quarantine /Applications/ButterStreamer.app`.
4. Permission prompts:
   - **Microphone**: macOS asks the first time Butter opens an input. Click **Allow**. If you clicked Don't Allow, turn it on in System Settings → Privacy & Security → Microphone.
   - **Screen & System Audio Recording**: when you choose system audio or a single app (OBS, Music, and so on) as the input. Allow it in System Settings → Privacy & Security → Screen Recording (macOS 15 calls it "Screen & System Audio Recording"), then quit and reopen Butter. Butter does not record the picture. No virtual audio driver is required.
   - **Automation** (Music / Spotify): only when Now Playing from those apps is turned on. Click **OK**.
   - **Incoming network connections**: only if the local metadata API is turned on and the firewall is enabled. Click **Allow**.
5. Pick a station (Rocket Radio, Rocket Radio Latino, El Rancho de Dallas), enter the `studio` DJ password, save it, and press **Connect**. Use **Test tone** first if you want to check the server before going live.

MP3 (LAME) and Opus libraries are bundled inside the app, so Homebrew is not needed. AAC uses Apple's built-in encoder.

## macOS says the app is damaged or malware / can't be opened

macOS Gatekeeper may warn that ButterStreamer is malware, is damaged, or can't be opened because Apple can't check it. This happens because the app isn't signed with an Apple Developer ID and isn't notarized by Apple (it uses a self-signed certificate). Use either of the fixes below only if you downloaded ButterStreamer from the [official GitHub releases](https://github.com/simcodallas/Butter-Streamer/releases) and trust that copy.

**Fix 1: System Settings (macOS 13, 14, and 15)**

1. Try to open **ButterStreamer** once, and dismiss the warning.
2. Open **System Settings → Privacy & Security** and scroll down to the **Security** section.
3. Next to the message about ButterStreamer, click **Open Anyway**, then confirm with your password or Touch ID and open the app.

On older macOS versions (macOS 13 and 14), you can instead right-click (or Control-click) **ButterStreamer** in Finder, choose **Open**, and confirm.

**Fix 2: Terminal**

If macOS still blocks the app, or there is no **Open Anyway** button, open **Terminal** and run:

```bash
xattr -dr com.apple.quarantine /Applications/ButterStreamer.app
```

This removes the download quarantine flag from ButterStreamer only. Then open the app again.

## Presets
On the **Presets** page, save your current configuration under a name, then load, rename, or delete it. The built-in **Rocket Radio** preset restores the three Rocket Radio stations and their default ports, selects System audio, and follows OBS streaming. It keeps your current silence settings and saved passwords.

**Export…** creates a `.butterpreset` JSON file. Passwords are left out unless you check **Include passwords**; that file then contains readable passwords, so share it privately. To import, use **Import preset…**, double-click a preset file, or drag it onto Butter Streamer. Imported passwords are saved in the Keychain. Disconnect before loading a preset.

## Setup and permissions
The setup checklist opens on first launch. Reopen it from **Help → Setup & Permissions…**, the Butter Streamer app menu, or the Audio and OBS pages. If OBS has saved WebSocket settings, Butter asks **Use OBS's saved connection?** before reading them. If a station rejects your password, the error links to the password field.

Official builds use the same signing certificate across updates, so macOS permissions and Keychain access should carry over from one update to the next. Moving from 0.2.3 or an earlier ad-hoc build may require allowing permissions and saving your password one more time.

## Rocket Radio

The owner's stations run AzuraCast 0.24.1 at `radio.myrocketradio.com` (documented address `192.3.55.76`). The public listener front is Icecast. The studio side is Liquidsoap's harbor: plain Icecast source protocol, mount `/`, no TLS. Each station has a DJ account whose username is `studio`. The password is the DJ password you type once; Butter stores it in the Keychain and does not put it in the settings file.

| Station | Short name | DJ port | Listener MP3 | Listener AAC | Public page |
|---|---|---|---|---|---|
| Rocket Radio | `rocket_radio` | 8005 | `/listen/rocket_radio/radio.mp3` (128k) | `/listen/rocket_radio/radio.aac` (64k) | `/public/rocket_radio` |
| Rocket Radio Latino | `rocket_radio_latino` | 8015 | `/listen/rocket_radio_latino/radio.mp3` | `/listen/rocket_radio_latino/radio.aac` | `/public/rocket_radio_latino` |
| El Rancho de Dallas | `dfw_radio` | 8025 | `/listen/dfw_radio/radio.mp3` | `/listen/dfw_radio/radio.aac` | `/public/dfw_radio` |

Host for all three: `radio.myrocketradio.com`. The display name is "El Rancho de Dallas" (lowercase "de"), matching AzuraCast. The short name stays `dfw_radio`.

The app ships these three as AzuraCast server profiles. Pick one, enter the DJ password, press Connect. The profile is already set to:

- type AzuraCast / Rocket Radio
- mount `/`
- source method `PUT` (Liquidsoap harbor also accepts legacy `SOURCE`; both are implemented and tested)
- TLS off
- username `studio`
- metadata login = the same DJ credentials

You can also log in the way some clients do when they only have a password box: set the username to `source` (or leave it blank) and put `studio:your-password` or `studio,your-password` in the password field. Butter splits that into a username and password *before* it builds the Basic header. That matters because Liquidsoap 2.2 harbor keeps only the first colon in a Basic token, so sending `source:studio:secret` would arrive as user `source` and password `studio`, and the real password would be thrown away. A password that itself contains `:` is left intact when the username is already `studio`, and the log warns that harbor may truncate it.

### Metadata on the harbor

While you are connected, Update now (and the file watcher, the HTTP API, and Now Playing) sends:

```http
GET /admin/metadata?mode=updinfo&mount=%2F&song=Artist%20-%20Title&charset=UTF-8 HTTP/1.0
Authorization: Basic …
```

to the **DJ port**, with the DJ username and password. Liquidsoap harbor answers `200` and `Updated metadatas for mount /`. AzuraCast then shows that title in now playing. If the update fails, Butter logs the status and body and leaves the audio connection up.

The main window also polls `https://radio.myrocketradio.com/api/nowplaying/<short_name>` and shows whether a live DJ is on, the current song, and the listener count.

### Silence disconnect

This is on by default: 300 seconds at or below **−50 dBFS**. The main window shows an orange countdown while the input is that quiet. When the timer finishes, Butter disconnects and logs that auto-reconnect will not run, so Liquidsoap can fall back to AutoDJ.

Auto-reconnect only runs after an unexpected drop (the socket died, a retryable HTTP error). It does **not** run after silence, after you press Disconnect, or after a 401/403/404. The only automatic way back on the air is **Auto-start when signal returns** (Signal section), which waits until audio is strictly above its threshold for the hold time. A manual disconnect while the board is still hot waits for the level to fall first, so the feature does not immediately undo the button.

Silence is measured on the captured signal **before** auto gain. Auto gain can lift a quiet noise floor toward the target; that boosted audio is what the meters and the encoder see, and it must not cancel the silence timer.

While **Follow OBS** is on, auto-start on signal does not run. If silence disconnects Butter and OBS is still live, Butter stays off until the next OBS start (you stop and start streaming in OBS again, or the next `StreamStateChanged` / `RecordStateChanged` start). A fresh look at "OBS is already streaming" does not undo the silence disconnect. Pressing Disconnect in Butter does the same: OBS staying live will not immediately reconnect you.

## OBS Studio

OBS 28 and later include obs-websocket v5. Butter and OBS run on the same Mac. No plugin and no extra library: Butter speaks the websocket itself.

1. In OBS, open **Tools → WebSocket Server Settings**.
2. Enable the WebSocket server.
3. Leave the port at **4455**, or set the same port in Butter's OBS page.
4. Set a password if you want one. In Butter, type it and press **Save OBS password to Keychain**. Leave it empty when OBS authentication is off. The password is not written into the settings file.
5. **Follow OBS** is on by default on a fresh install, following **Streaming** (OBS's Start Streaming / Stop Streaming). You can follow **Recording**, or **Either**, or turn it off. Saved settings from earlier versions keep whatever they had.
6. The main window shows **OBS: connected**, **Waiting for OBS**, or **OBS: auth failed**. While OBS is closed, Butter stays idle and shows **Waiting for OBS**.
7. **Use OBS audio** (on the OBS page and the Audio page) sets unmuted microphones, mixers and audio capture sources in OBS to **Monitor and Output**, then captures the OBS app. Browser sources, media sources and other non-capture sources are skipped unless they are the only audio in OBS. Muted sources are skipped. The line under the button reports how many sources changed. **Turn off OBS monitoring** puts the sources Butter changed back to **Monitor Off**. In OBS, **Settings → Audio → Advanced → Monitoring Device** must be the output you listen on, or you will not hear the monitored sound and Butter will not capture it. If OBS also captures desktop or system audio (macOS Screen Capture with audio, or a Desktop Audio source), monitoring can create an echo loop: mute that source in OBS, or use **System audio** in Butter instead. If OBS is not connected, or it rejected the password, the button explains what to fix and changes nothing.
8. If the socket closes or OBS quits, Butter retries after 1, 2, 4, 8, then 15 seconds. It does not hammer the port. A bad password waits 15 seconds between tries and stays on **auth failed** until the password or the server changes.
9. When the websocket connects, Butter reads the current stream and record status. If OBS is already live, Butter connects with the server profile selected in the window.
10. Optional: **Also start and stop OBS from Butter**. Connect / Disconnect in Butter then sends Start Stream or Stop Stream (Start Record / Stop Record when Follow is Recording; Either controls streaming).

Authentication is the v5 challenge: `Base64(SHA256(Base64(SHA256(password + salt)) + challenge))`.

## Auto gain

The Audio page has **Auto gain**. It moves a gain stage toward a target RMS, default **−16 dBFS** (in the neighborhood of −16 LUFS for typical speech and music; it is an RMS meter, not a BS.1770 loudness meter). The target and the maximum boost (default **+12 dB**) are adjustable.

Gain comes down with a 0.15 s attack and comes up with a 2 s release, so a short pause does not pump. At or below −50 dBFS the gain freezes instead of winding all the way to the cap. A brick-wall limiter at **−1 dBFS** sits after the gain and before the encoder, so a boost cannot clip the codec. The applied gain is shown next to the meters (`Auto +3.2 dB`). With Auto gain off, the manual input-gain slider is the trim, and the meters show that fixed gain in dB.

## Audio sources (Mac)

- **Input device** — microphone or interface, same as before.
- **System audio** — ScreenCaptureKit, everything playing on the Mac except Butter's own audio. This is the default source on a fresh Mac install. Saved settings keep the source they already had.
- **Application** — ScreenCaptureKit of one running app (OBS, Music, a browser). Refresh the list after you open the app. If it is not running, Butter says so and does not pretend to capture it. **Use OBS audio** picks OBS here for you.
- **Test tone** — 440 Hz, to check the server.

The first time you pick system audio or an application, macOS shows the Screen Recording prompt. If you decline, the status line tells you to enable Butter Streamer under System Settings → Privacy & Security → Screen & System Audio Recording, then quit and reopen. The source stays selected so the prompt is not replaced by a silent fallback to the microphone.

## Build on a Mac

1. Install Xcode 15 or newer (Swift 5.9, macOS 13 SDK).
2. Install the codecs and the project generator:

```bash
brew install xcodegen lame opus
```

3. Generate the Xcode project and open it:

```bash
xcodegen generate
open ButterStreamer.xcodeproj
```

4. Run the **ButterStreamer** scheme. For iPhone or iPad, run **ButterStreamerIOS**.

`swift test` runs the engine tests. On a Mac without a local Icecast, the integration tests skip; everything else still runs. LAME and Opus are loaded with `dlopen`, first from `Contents/Frameworks` inside the app bundle, then from `/opt/homebrew/lib` or `/usr/local/lib`.

To build the same self-contained app the release uses (universal, codecs bundled; local builds are ad-hoc signed unless a signing identity is set):

```bash
bash scripts/build-codecs-macos.sh codecs          # LAME 3.100 + Opus 1.5.2, arm64 + x86_64, macOS 13+
xcodebuild -project ButterStreamer.xcodeproj -scheme ButterStreamer -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO ENABLE_HARDENED_RUNTIME=NO build
bash scripts/package-macos.sh DerivedData/Build/Products/Release/ButterStreamer.app release-out codecs
```

The GitHub Actions workflow (`.github/workflows/ci.yml`) runs exactly this on every push, and on a `v*` tag it publishes the zip and DMG as a GitHub Release.

MP3 on iOS needs a `libmp3lame` you built for the iOS SDK and embedded in the app. Until then, switch the encoder to AAC. AAC uses AudioToolbox on both Mac and iOS and is wrapped in ADTS (`audio/aac`), which Icecast and the harbor accept.

### Try a server before the microphone

Turn on **Test tone** on the live screen, pick a station, save the password, and press Connect. The tone is a 440 Hz sine. Silence disconnect will not fire while it is running, because it is well above −50 dBFS. Switch back to the input device when you are done.

## Test servers

Docker, from the repo root:

```bash
docker compose up --build
```

- Icecast on port 8000. Source user `source`, source password `butter`, admin user `admin`, admin password `butter`. Pick any mount, for example `/live`.
- Liquidsoap harbor on port 18005, mount `/`, username `studio`, password `secret`, no TLS. This is the stand-in for AzuraCast's DJ input. Disconnecting (including a silence disconnect) drops the harbor source so the fallback ("AutoDJ") is what remains.

Without Docker, on Ubuntu 24.04:

```bash
sudo apt-get install icecast2 liquidsoap libmp3lame-dev libopus-dev
bash scripts/start-test-servers.sh
swift test
```

`scripts/integration-test.sh` starts those servers and runs `swift test`.

Do not point a test at `radio.myrocketradio.com:8005`. No production DJ password is in this repo, and the integration tests only dial `127.0.0.1`.

## Metadata HTTP API

Default bind is `127.0.0.1:8756`. Set a token in Metadata settings if anything other than your own machine can reach the port.

```bash
curl -s -X POST http://127.0.0.1:8756/metadata \
  -H 'Content-Type: application/json' \
  -H 'Authorization: Bearer YOUR_TOKEN' \
  -d '{"artist":"Ada","title":"Signal","album":"LP","artwork_url":"https://example.com/a.jpg"}'

curl -s http://127.0.0.1:8756/nowplaying -H 'X-Api-Token: YOUR_TOKEN'

# one-line form, and a GET for buttons that cannot POST
curl -s -X POST http://127.0.0.1:8756/metadata -H 'Content-Type: text/plain' -d 'Ada - Signal'
curl -s 'http://127.0.0.1:8756/metadata?song=Ada%20-%20Signal'
```

Omit the token headers when the token field is empty. The song file watcher accepts a whole file, the first line, or the last line, and treats `Artist - Title` the same way BUTT does. Prefix, suffix, UTF-8 or Latin-1, and a minimum interval are in Metadata settings. Latin-1 is percent-encoded from the ISO-8859-1 bytes (`é` becomes `%E9`).

On macOS, Apple Music and Spotify are read with `NSAppleScript` when those toggles are on. macOS will ask for Automation permission.

## Settings files

Export from the Servers page writes JSON. Passwords stay in the Keychain unless you check "Include passwords". A BUTT `.buttrc` can be imported: `[audio]`, `[serverN]` (`address`, `port`, `mount`, `usr`, `pwd` or `password`, `type` 0 = Icecast and 1 = Shoutcast), `[record]`, gain, and `song_path`. The importer covers that subset, not every GUI key BUTT writes.

## Code signing, notarization, App Store

Direct distribution (Developer ID, notarized) is the build that matches this app:

- Hardened Runtime is on in `project.yml`. The entitlements allow microphone input, Apple Events (Music/Spotify), plus incoming and outgoing network, so a notarized build can capture audio and run the local metadata API.
- The GitHub release build is **signed with a long-lived self-signed certificate, with Hardened Runtime off** (`ENABLE_HARDENED_RUNTIME=NO`). Hardened Runtime's library validation would refuse to `dlopen` codec dylibs without a Developer ID, and notarization needs a Developer ID anyway. A Developer ID build should sign the bundled dylibs with the same Team ID and keep Hardened Runtime on.
- The Mac target is **not** sandboxed. Sandboxing fights ScreenCaptureKit, a user-chosen recordings folder, and a localhost server on a port you pick. If you turn the sandbox on, you will also need user-selected file access and you should expect system-audio capture to get harder.
- `scripts/package-macos.sh` already puts `libmp3lame.0.dylib` and `libopus.0.dylib` inside `Contents/Frameworks`. For Developer ID, sign them with the same Team ID. See `THIRD_PARTY_NOTICES.md` for the LGPL.
- Notarize with `notarytool` after signing. The microphone prompt comes from `NSMicrophoneUsageDescription`. System audio additionally needs Screen Recording (`NSScreenCaptureUsageDescription`). Music and Spotify need Automation (`NSAppleEventsUsageDescription`).

The Mac App Store is a poor fit for the system-audio path and for bundling LAME. A sandbox-friendly subset (microphone, AAC, outgoing Icecast, no local metadata server) could be carved out later. It is not the configuration checked in.

On iOS the plist asks for the microphone, local network, and the `audio` background mode so a locked phone can keep the input session running. Background capture still depends on iOS not suspending an active `AVAudioEngine` record session; that has not been tried on a device in this project. System audio does not exist on iOS. There is no menu-bar extra on iOS; the Mac app has one with connect and a metadata field.

## What was verified here

This workspace is Linux, without Xcode. Verified by `swift test` against real local processes:

- Silence timer: threshold (including exactly −50 dBFS), countdown, non-finite samples, disable, zero duration, and one-shot firing.
- Session policy: silence does not auto-reconnect; a dropped connection does; 401 does not; manual disconnect does not; auto-start works after silence and does not undo a manual disconnect while the level stays hot. With the OBS hold set, auto-start does not fire. The engine test drives that policy through a fake socket and checks it does not dial again.
- obs-websocket v5: SHA-256, the password/salt/challenge authentication string, Hello / Identify / stream and record events / GetStreamStatus parsing, and the link policy (match an already-live OBS, do not restart after silence until the next start event, ignore a reconnect of OBS's own output, follow streaming or recording or either).
- Auto gain and the brick-wall limiter: boost cap, cut toward the target, gate freeze, attack faster than release, ceiling, and an engine case where the meters sit above −50 dBFS after the boost while the silence countdown still runs on the pre-gain level. Manual gain is unchanged when auto gain is off.
- A v0.1 settings file that has no OBS or auto-gain keys still loads.
- Icecast 2.4.4 on `127.0.0.1:8000`: `PUT` and `SOURCE` both returned `HTTP/1.0 200 OK`, a LAME MP3 payload was accepted, and `/admin/metadata` returned `Metadata update successful`.
- Liquidsoap 2.2.4 harbor on `127.0.0.1:18005` with mount `/`, `icy=true`, and DJ auth: `PUT` and `SOURCE` both returned 200 with `audio/mpeg` and the `ice-*` headers. `/admin/metadata?...&mount=%2F&song=...` returned `Updated metadatas for mount /`. A wrong password returned 401 and is marked non-retryable.
- LAME produced an MP3 frame sync. Opus produced an `OggS` page when libopus was installed. ADTS header bits, Ogg CRC, ICY insertion, percent-encoding (UTF-8 and Latin-1), the metadata HTTP API, AzuraCast JSON fixtures captured from the public API, and a live read of `https://radio.myrocketradio.com/api/nowplaying/dfw_radio` (short code `dfw_radio`, public player URL, station name).
- Settings round-trip and a sample `.buttrc` import.

Verified on GitHub Actions macOS runners (latest stable Xcode):

- `swift test` on macOS, including an AudioToolbox AAC test that encodes 2 s of audio at 44.1/48 kHz, stereo and mono, and walks the ADTS frame chain.
- The Mac app compiles as a universal (arm64 + x86_64) Release build, and the iOS app compiles for the Simulator.
- The packaged app: bundled LAME/Opus load and export the symbols the app resolves, `otool -L` shows no Homebrew paths, `codesign --verify --deep --strict` passes on the app and on the copy inside the zip, and the app launches and keeps running for 8 seconds.

Not verified:

- Live audio capture (microphone, audio interfaces, ScreenCaptureKit system audio, ScreenCaptureKit of a single app), the Screen Recording permission prompt, Keychain, and AppleScript Now Playing on a real Mac. CI runners have no audio hardware and no person to answer prompts.
- A real OBS Studio process. The websocket messages and the start/stop policy are unit-tested. Nothing in this workspace opened port 4455 or clicked Start Streaming.
- Streaming from the app itself to a server. The engine is tested against local Icecast and Liquidsoap on Linux; the app UI path to a real AzuraCast station has not been exercised.
- The iOS app on a device.
- Shoutcast v1/v2 against a live DNAS. The byte layouts are unit-tested only.
- TLS Icecast. The Apple path uses `Network.framework`; Linux tests are plain TCP, which is what Rocket Radio's DJ ports use.
- Docker images. Docker is not installed here. The same Icecast and Liquidsoap packages were installed with apt and used for the tests above. `docker compose up --build` is the path on a Mac.
- A connection to production. None was attempted.

## Layout

- `Sources/StreamingCore` — levels, silence and auto-start, auto gain and limiter, reconnect policy, obs-websocket v5 messages and the OBS link policy, Icecast/Shoutcast/harbor wire formats, metadata, AzuraCast presets and now-playing parser, LAME/Opus encoders, recording names, the engine.
- `App/Shared`, `App/macOS`, `App/iOS` — SwiftUI. `project.yml` is the XcodeGen spec.
- `Tests/StreamingCoreTests` — unit tests, fixtures captured from the public now-playing API, and integration tests that skip when port 8000 or 18005 is closed.

## Gaps

- Ogg Vorbis and FLAC encoders are not linked. WAV recording covers a lossless local copy. Opus works when libopus is installed, but the bitrate stays at libopus's default because the encoder control call is variadic and is not safe to make through `dlopen` on Apple silicon.
- In-band ICY metadata is implemented and off by default. Turn it on only for Shoutcast, or for a server you know is reading `icy-metaint`. AzuraCast should use the harbor `/admin/metadata` path instead.
- ScreenCaptureKit (system audio and per-app audio) needs a logged-in Mac user and Screen Recording permission. BlackHole or Loopback remains a fallback: install it and pick that input device. It is not required.
- OBS sync needs OBS 28 or newer on the same Mac, with the built-in WebSocket server enabled. Butter does not ship an OBS plugin.
- iOS MP3 depends on an embedded LAME build that this repo does not produce. Use AAC on iOS until that library is added.

### Signing in CI
Official builds read `BUTTER_SIGNING_P12` (a base64-encoded PKCS#12) and `BUTTER_SIGNING_PASSWORD` from GitHub Actions secrets. CI imports the certificate into a temporary keychain. When those secrets are unavailable, as in forks, the build falls back to ad-hoc signing.
