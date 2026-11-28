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

1. Engine, library index, metadata dedupe, single Spotify/SoundCloud tracks ← current
2. Albums/playlists, tag read-back checks, rekordbox XML handoff
3. Fingerprint dedupe, failure handling, Spotify official-API fallback
4. Apple Music resolver
5. Design polish
