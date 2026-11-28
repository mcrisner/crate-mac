# Crate

Native macOS app that turns a pasted Spotify / SoundCloud link into a tagged,
rekordbox-ready file in a flat library folder, skipping anything already there.

## Build

```bash
./scripts/build-app.sh          # release build → build/Crate.app (ad-hoc signed)
./scripts/build-app.sh debug    # debug build
swift test                      # normalizer + link-detection tests
```

Open `Package.swift` in Xcode to edit or debug.

## Where things live

- Library (read-only to Crate, except new files moved in): `~/Music/library`
- Staging: `~/Library/Caches/Crate/staging`
- Engines (uv env with pinned spotDL, scdl, yt-dlp, mutagen), index, archives, history:
  `~/Library/Application Support/Crate`

## Phases

1. Engine, library index, metadata dedupe, single tracks ✓
2. Albums/playlists, tag read-back checks, rekordbox XML handoff ✓ (import confirmed in rekordbox 7.2.2)
3. Fingerprint dedupe, failure handling (retry → update engines → other providers/candidates → song.link → pasted link → Needs attention), Spotify official-API fallback ✓
4. Apple Music songs, albums, and public playlists (metadata from Apple; audio matched through spotDL) ✓
5. Design polish ✓

## Testing

```bash
.build/debug/crate-cli <links…>                 # run the real pipeline headlessly
.build/debug/crate-cli --pick-first <link>      # auto-pick the first candidate on a failed match
```

## Notes

- spotDL's default (no-login) mode returns no ISRC or genre. Add a Spotify developer app in Settings for the official-API fallback.
- song.link/Odesli now requires an API key; without one, step 4 is skipped and logged.
