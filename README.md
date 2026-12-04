# Crate for macOS

A crate-digging tool for DJs. Search Apple Music, Spotify and SoundCloud or paste links to download the best available audio, auto-tagged into one library folder. Skips duplicates, upgrades low-bitrate files, and exports playlists to rekordbox.

## Install

Requires macOS 26 or later on Apple Silicon.

1. Download `Crate-<version>.dmg` from the latest [release](../../releases/latest).
2. Open it. Drag Crate into the Applications folder, then open Crate from Applications.
3. If macOS says Crate can't be opened, go to **System Settings > Privacy & Security** and click **Open Anyway** next to the message about Crate in the Security section at the bottom.
4. On first launch, click **Install** on the setup screen to install the tools Crate needs. Crate uses [Homebrew](https://brew.sh) for these, so install Homebrew first if you don't have it.

Updates arrive automatically. Click **Install** when Crate says a new version is available, and it will relaunch on the new version.

Music goes to `Music/library` in your home folder by default. Change it in Settings.

## YouTube Music cookies (better quality)

Without cookies, most Spotify and Apple Music tracks come out at 128 kbps. With a YouTube Music Premium account you can get 256 kbps.

1. In your browser, sign in to <https://music.youtube.com>.
2. Use a cookies.txt export browser extension to save the cookies for that site as a `.txt` file in Netscape format.
3. In Crate, open **Settings**, and next to **YouTube Music cookies** click **Choose…** and select the file.

Anyone with that file can use your account, so keep it private. Export it again if quality drops back to 128 kbps.

## rekordbox

Click **rekordbox** on the Queue page for instructions. Crate only writes an XML file that you import, so it never touches rekordbox's own database.
