# Crate

A crate-digging tool for DJs on macOS. Search Apple Music, Spotify and SoundCloud, or paste links, to download the best available audio, tagged into one library folder. Crate skips tracks you already have, finds higher-quality copies of files you own, and hands albums and playlists to rekordbox through an XML import.

Requires macOS 26 or later on Apple Silicon.

## Install

1. Download `Crate-<version>.zip` from [Releases](https://github.com/mcrisner/crate-mac/releases/latest) and unzip it.
2. Drag **Crate** into Applications.
3. Open it. Crate isn't notarized by Apple, so macOS blocks the first launch. Open **System Settings › Privacy & Security**, scroll down, and click **Open Anyway** next to the message about Crate. You only do this once per version.
4. On first run Crate checks for its tools. It needs [Homebrew](https://brew.sh); the setup screen shows each install command and runs it only when you click Install.

Crate checks for new versions once a day (or **Crate › Check for Updates…**). To update, download the new zip, quit Crate, and replace the app in Applications. Your library, settings and history are kept.

## Where things live

- Library: `~/Music/library` (change it in Settings)
- rekordbox import file: `~/Music/rekordbox-import.xml`
- Download engines, index, history: `~/Library/Application Support/Crate`
- Staging: `~/Library/Caches/Crate/staging`

## YouTube Music cookies (optional)

Without them, Spotify and Apple Music tracks come from YouTube Music at AAC 128 kbps. With a YouTube Music Premium account's cookies, they come at AAC 256 kbps. Sign in to music.youtube.com, export the site's cookies in Netscape `cookies.txt` format with a browser extension, and choose the file in Settings. Keep that file private. If downloads drop back to 128 kbps, export it again.

## Build from source

Needs Xcode 26 or later.

```bash
./scripts/build-app.sh          # release build → build/Crate.app (ad-hoc signed)
./scripts/release.sh            # also zips it for a GitHub release
swift test                      # unit tests
```

The version comes from the `VERSION` file.

## Personal use

Crate drives spotDL, scdl and yt-dlp. Respect the terms of the services you download from and the rights of the artists.
