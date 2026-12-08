# Butter Streamer

A native encoder and stream client for live internet radio. It puts a microphone, an audio interface, or (on macOS) system audio on an Icecast, Shoutcast, or AzuraCast live-DJ harbor, and it pushes song metadata in from the window, a watched text file, a small local HTTP API, or Now Playing on the Mac.

The macOS app targets macOS 13 and later. The same SwiftUI screens target iPhone and iPad on iOS 16 and later. The streaming engine is a Swift package, `StreamingCore`, and that package builds and tests on Linux.

BUTT ([broadcast using this tool](https://danielnoethen.de/butt/)) is the feature reference. Its code is GPL and is not copied here.

## Download and first run (Mac)

1. Download `ButterStreamer-macOS.dmg` (or `ButterStreamer-macOS.zip`) from the [latest release](https://github.com/simcodallas/Butter-Streamer/releases/latest).
2. DMG: open it and drag **ButterStreamer** onto **Applications**. Zip: double-click it and move `ButterStreamer.app` to `/Applications`.
3. The app is **ad-hoc signed, not notarized**, so macOS blocks the first launch with "Apple could not verify…" or "unidentified developer". Open it once in one of these ways:
   - In Finder, **right-click (or Control-click) ButterStreamer → Open**, then click **Open** in the dialog. (macOS 13–14.)
   - Or try to open it normally, then go to **System Settings → Privacy & Security**, scroll to the message about ButterStreamer, click **Open Anyway**, confirm with your password, and click **Open**. On macOS 15 and later this is the only way.
   - Terminal alternative: `xattr -dr com.apple.quarantine /Applications/ButterStreamer.app`.
4. Permission prompts:
   - **Microphone**: macOS asks the first time Butter opens an input. Click **Allow**. If you clicked Don't Allow, turn it on in System Settings → Privacy & Security → Microphone.
   - **Screen & System Audio Recording**: only when you choose system audio as the input. Allow it in System Settings → Privacy & Security → Screen Recording (macOS 15 calls it "Screen & System Audio Recording"), then quit and reopen Butter.
   - **Automation** (Music / Spotify): only when Now Playing from those apps is turned on. Click **OK**.
   - **Incoming network connections**: only if the local metadata API is turned on and the firewall is enabled. Click **Allow**.
5. Pick a station (Rocket Radio, Rocket Radio Latino, El Rancho de Dallas), enter the `studio` DJ password, save it, and press **Connect**. Use **Test tone** first if you want to check the server before going live.

MP3 (LAME) and Opus libraries are bundled inside the app, so Homebrew is not needed. AAC uses Apple's built-in encoder.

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

To build the same self-contained app the release uses (universal, ad-hoc signed, codecs bundled):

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
- The GitHub release build is **ad-hoc signed with Hardened Runtime off** (`ENABLE_HARDENED_RUNTIME=NO`). Hardened Runtime's library validation would refuse to `dlopen` ad-hoc signed codec dylibs, and notarization needs a Developer ID anyway. A Developer ID build should sign the bundled dylibs with the same Team ID and keep Hardened Runtime on.
- The Mac target is **not** sandboxed. Sandboxing fights ScreenCaptureKit, a user-chosen recordings folder, and a localhost server on a port you pick. If you turn the sandbox on, you will also need user-selected file access and you should expect system-audio capture to get harder.
- `scripts/package-macos.sh` already puts `libmp3lame.0.dylib` and `libopus.0.dylib` inside `Contents/Frameworks`. For Developer ID, sign them with the same Team ID. See `THIRD_PARTY_NOTICES.md` for the LGPL.
- Notarize with `notarytool` after signing. The microphone prompt comes from `NSMicrophoneUsageDescription`. System audio additionally needs Screen Recording (`NSScreenCaptureUsageDescription`). Music and Spotify need Automation (`NSAppleEventsUsageDescription`).

The Mac App Store is a poor fit for the system-audio path and for bundling LAME. A sandbox-friendly subset (microphone, AAC, outgoing Icecast, no local metadata server) could be carved out later. It is not the configuration checked in.

On iOS the plist asks for the microphone, local network, and the `audio` background mode so a locked phone can keep the input session running. Background capture still depends on iOS not suspending an active `AVAudioEngine` record session; that has not been tried on a device in this project. System audio does not exist on iOS. There is no menu-bar extra on iOS; the Mac app has one with connect and a metadata field.

## What was verified here

This workspace is Linux, without Xcode. Verified by `swift test` against real local processes:

- Silence timer: threshold (including exactly −50 dBFS), countdown, non-finite samples, disable, zero duration, and one-shot firing.
- Session policy: silence does not auto-reconnect; a dropped connection does; 401 does not; manual disconnect does not; auto-start works after silence and does not undo a manual disconnect while the level stays hot. The engine test drives that policy through a fake socket and checks it does not dial again.
- Icecast 2.4.4 on `127.0.0.1:8000`: `PUT` and `SOURCE` both returned `HTTP/1.0 200 OK`, a LAME MP3 payload was accepted, and `/admin/metadata` returned `Metadata update successful`.
- Liquidsoap 2.2.4 harbor on `127.0.0.1:18005` with mount `/`, `icy=true`, and DJ auth: `PUT` and `SOURCE` both returned 200 with `audio/mpeg` and the `ice-*` headers. `/admin/metadata?...&mount=%2F&song=...` returned `Updated metadatas for mount /`. A wrong password returned 401 and is marked non-retryable.
- LAME produced an MP3 frame sync. Opus produced an `OggS` page when libopus was installed. ADTS header bits, Ogg CRC, ICY insertion, percent-encoding (UTF-8 and Latin-1), the metadata HTTP API, AzuraCast JSON fixtures captured from the public API, and a live read of `https://radio.myrocketradio.com/api/nowplaying/dfw_radio` (short code `dfw_radio`, public player URL, station name).
- Settings round-trip and a sample `.buttrc` import.

Verified on GitHub Actions macOS runners (latest stable Xcode):

- `swift test` on macOS, including an AudioToolbox AAC test that encodes 2 s of audio at 44.1/48 kHz, stereo and mono, and walks the ADTS frame chain.
- The Mac app compiles as a universal (arm64 + x86_64) Release build, and the iOS app compiles for the Simulator.
- The packaged app: bundled LAME/Opus load and export the symbols the app resolves, `otool -L` shows no Homebrew paths, `codesign --verify --deep --strict` passes on the app and on the copy inside the zip, and the app launches and keeps running for 8 seconds.

Not verified:

- Live audio capture (microphone, audio interfaces, ScreenCaptureKit system audio), the permission prompts, Keychain, and AppleScript Now Playing on a real Mac. CI runners have no audio hardware and no person to answer prompts.
- Streaming from the app itself to a server. The engine is tested against local Icecast and Liquidsoap on Linux; the app UI path to a real AzuraCast station has not been exercised.
- The iOS app on a device.
- Shoutcast v1/v2 against a live DNAS. The byte layouts are unit-tested only.
- TLS Icecast. The Apple path uses `Network.framework`; Linux tests are plain TCP, which is what Rocket Radio's DJ ports use.
- Docker images. Docker is not installed here. The same Icecast and Liquidsoap packages were installed with apt and used for the tests above. `docker compose up --build` is the path on a Mac.
- A connection to production. None was attempted.

## Layout

- `Sources/StreamingCore` — levels, silence and auto-start, reconnect policy, Icecast/Shoutcast/harbor wire formats, metadata, AzuraCast presets and now-playing parser, LAME/Opus encoders, recording names, the engine.
- `App/Shared`, `App/macOS`, `App/iOS` — SwiftUI. `project.yml` is the XcodeGen spec.
- `Tests/StreamingCoreTests` — unit tests, fixtures captured from the public now-playing API, and integration tests that skip when port 8000 or 18005 is closed.

## Gaps

- Ogg Vorbis and FLAC encoders are not linked. WAV recording covers a lossless local copy. Opus works when libopus is installed, but the bitrate stays at libopus's default because the encoder control call is variadic and is not safe to make through `dlopen` on Apple silicon.
- In-band ICY metadata is implemented and off by default. Turn it on only for Shoutcast, or for a server you know is reading `icy-metaint`. AzuraCast should use the harbor `/admin/metadata` path instead.
- ScreenCaptureKit needs a logged-in Mac user and Screen Recording permission. BlackHole or Loopback is the documented fallback.
- iOS MP3 depends on an embedded LAME build that this repo does not produce. Use AAC on iOS until that library is added.
