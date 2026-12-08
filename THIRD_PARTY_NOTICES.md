# Third-party notices

Butter Streamer does not copy BUTT. BUTT is GPL; this project is a separate implementation of the same job (encode audio, push it at an Icecast or Shoutcast server, update the song title).

## LAME

MP3 encoding calls [LAME](https://lame.sourceforge.io/) (`libmp3lame`) through `dlopen`. LAME is licensed under the GNU Lesser General Public License, version 2. The sources are not vendored in this repository.

If you ship the app with LAME linked or bundled, you need to follow the LGPL: ship the LAME license, and either dynamically link a replaceable library or offer the object files a user would need to relink. Pointing the app at a `libmp3lame.dylib` you built yourself satisfies the dynamic-link path. A Homebrew install is fine for your own machine and is not a distribution.

The release builds (GitHub Releases) bundle an unmodified LAME 3.100, built from the upstream source tarball by `scripts/build-codecs-macos.sh`, as a separate replaceable `Contents/Frameworks/libmp3lame.0.dylib`. You can swap in your own build of the same library. The LAME license is in `Contents/Resources/Licenses/LAME-COPYING.txt`, and the source is at https://lame.sourceforge.io/.

## Opus

Opus encoding calls [libopus](https://opus-codec.org/) through `dlopen` when that library is installed. Opus is BSD-licensed. Release builds bundle libopus 1.5.2 built from the upstream tarball as `Contents/Frameworks/libopus.0.dylib`, with its license in `Contents/Resources/Licenses/OPUS-COPYING.txt`.

## Apple frameworks

AAC encoding uses AudioToolbox, which ships with macOS and iOS. Core Audio, AVFoundation, and ScreenCaptureKit are system frameworks.

## Servers used only as peers

Icecast, Liquidsoap, Shoutcast, and AzuraCast are not linked into the app. The Docker files install them so you can test a connection. Their licenses (GPL for Icecast and Liquidsoap, AzuraCast's AGPL, and Shoutcast's own license) apply to those servers, not to this client.
