# ns3

Music streaming app: **Flutter UI + Rust backend (FFI)**, jo JS extensions load
kar ke unse songs stream karta hai.

- **App name:** ns3
- **Android applicationId:** `com.music.ns3`
- **Owner / Author:** Issan Naik
- **Extension format:** `.ns3ext` (ZIP with `manifest.json` + `index.js`)
- **Built APK:** [`artifacts/ns3-release.apk`](artifacts/ns3-release.apk) (arm64, debug-signed)

## Structure

```
ns3/
├── app/                          Flutter application
│   ├── lib/
│   │   ├── main.dart             Bootstrap, background audio init, theme
│   │   ├── backend.dart          Compatible BackendClient facade
│   │   ├── models.dart           Track / Album / Artist / StreamInfo (+source)
│   │   ├── play.dart             Shared "start playback and open player"
│   │   ├── paths.dart            Native filesDir channel
│   │   ├── services/
│   │   │   ├── extension_manager.dart   Package manager + one isolate/extension
│   │   │   ├── extension_session.dart   Worker isolate + host FFI bridge
│   │   │   ├── provider_router.dart     Capability routing + circuit breaker
│   │   │   ├── extension_settings.dart  Shared derived extension settings
│   │   │   ├── downloads_manager.dart   Persistent offline download queue
│   │   │   ├── download_enrichment.dart Post-download metadata/cover/lyrics/tags
│   │   │   ├── metadata_service.dart    Multi-provider metadata enrichment + cache
│   │   │   ├── lyrics_service.dart      TTML/ELRC/LRC lyrics pipeline + cache
│   │   │   ├── audio_tagger.dart        FFI wrapper for embedded audio tagging
│   │   │   ├── local_library_service.dart Local scan/index, covers, retagging
│   │   │   ├── library_dedup.dart       ISRC/metadata duplicate detection
│   │   │   ├── smart_playlists.dart     Rule evaluator + built-in templates
│   │   │   ├── library_stats.dart       Listening stats and summaries
│   │   │   ├── playlist_transfer.dart   JSON/M3U playlist import/export
│   │   │   ├── backup_service.dart      ns3-backup JSON create/restore
│   │   │   ├── extension_health.dart    Extension health report builder
│   │   │   ├── lyric_models.dart         Word/syllable synced lyrics models
│   │   │   ├── player_controller.dart   Global player + queue + background
│   │   │   └── library_store.dart       Liked songs, recents, smart playlists, theme
│   │   ├── shell/app_shell.dart  Bottom navigation + mini player
│   │   ├── screens/              Home, Library, Downloads, Search, Settings,
│   │   │                         Extensions, player, collection, artist,
│   │   │                         smart playlists, stats, backup/restore, retag
│   │   └── widgets/              CoverArt, MiniPlayer, ExtensionSettingsForm,
│   │                             Download actions / offline badges
│   ├── assets/                   App icons and fonts (extensions live in
│   │                             the separate ns3-extensions repository)
│   └── android/                  Gradle project (applicationId com.music.ns3)
├── backend/                      Rust extension runtime
│   ├── src/
│   │   ├── host.rs               Loads .ns3ext, owns QuickJS runtime
│   │   ├── natives.rs            http / file / storage / log / crypto
│   │   ├── auth.rs               PKCE OAuth helpers
│   │   ├── prelude.js            JS API surface (http, storage, file, ...)
│   │   ├── ffi.rs                C ABI for Flutter
│   │   ├── env.rs                Sandbox + HTTP client + storage
│   │   ├── manifest.rs           Manifest parsing + domain allowlist
│   │   ├── package.rs            .ns3ext validation / installed registry
│   │   ├── settings.rs           Manifest settings + secrets separation
│   │   ├── trust.rs              SHA-256 + Ed25519 trust tiers
│   │   ├── tagging.rs            Embedded FLAC/MP3/M4A/Ogg tags via lofty
│   │   └── registry.rs           HTTPS registry fetch/cache/install
│   ├── examples/probe.rs         End-to-end runtime check
│   └── tests/                    Manifest, package/registry, FFI & runtime tests
├── tools/ffi_smoke/              Pure Dart checks of the Rust FFI layer
├── scripts/build-android.sh      Cross-compiles the Rust library for Android
└── artifacts/ns3-release.apk     Ready-to-install APK
```

## Features

- Search YouTube Music (official songs, albums, artists, playlists only)
- Album / artist / playlist browsing
- HLS audio playback (full songs), with progressive URL fallback
- Background playback + media notification controls (`just_audio_background`)
- Persistent mini player, full player with queue, shuffle and repeat
- Liked songs and recently played, stored locally
- Bottom navigation: Home, Library, Search, Settings
- Material 3 Expressive theme (seed color, light/dark/system)
- Multi-extension platform (P0): generic manifest-driven settings UI,
  package/registry install, enable/disable/uninstall, capability-aware provider
  routing with fallback + circuit breaker, and source provenance through the UI
- Persistent offline downloads (P1): queue/pause/resume/retry/cancel/remove/
  clear with progress, storage accounting, localised HLS playback and offline
  library UI integrated into Library, Settings and track menus
- Rich metadata, lyrics & tagging (P2): multi-provider metadata merge with
  field provenance, source-scoped persistent caches, enhanced TTML/ELRC/LRC
  lyrics, `.lrc` sidecars and embedded cover/tags/lyrics on downloaded audio
- Library tools (P3): MediaStore local scan with embedded tag/cover cache,
  single-file retagging, ISRC/metadata duplicate cleanup, smart playlists,
  listening stats, playlist JSON/M3U import-export, JSON backup/restore,
  extension health diagnostics and per-extension log viewer

## Extension platform (P0)

- **Remote extensions repository:** Extensions live separately in
  `https://github.com/ns3app/ns3-extensions` and load through the official
  registry (`https://raw.githubusercontent.com/ns3app/ns3-extensions/main/registry.json`).
  No `.ns3ext` packages are bundled inside the app repository or APK.
  On fresh install, the app downloads and installs official extensions during
  boot; on later launches it boots immediately from disk and checks for
  updates in the background. Each enabled extension runs in its own Dart
  worker isolate; a failure in one does not take down the others.
- **Package format:** a `.ns3ext` is a ZIP containing only `manifest.json` and
  `index.js`. The Rust helpers reject extra entries/directories, encrypted
  archives, oversized files (≤25 MB archive, ≤1 MB manifest, ≤10 MB script,
  ≤32 MB uncompressed, compression ratio cap) and unsafe paths.
- **Runtime features:** `requiredRuntimeFeatures` is validated against
  `http@1`, `storage@1`, `file@1`, `auth@1`, `utils@1`, `fetch@1`; unsupported
  features install as packages but fail at load with a clear error.
- **Trust:** tiers are `unverified < checksum < signed`. Signed packages use
  Ed25519 over `<name>|<version>|<sha256>|<url>`; public keys are base64 or
  `ed25519:` prefixed. Registry installs require at least checksum trust.
- **Registry:** HTTPS-only (localhost HTTP allowed for development), size-capped,
  redirects re-validated after each hop, index cached under
  `extensions/registry.json`, updates computed against installed versions.
- **Settings & secrets:** non-secret values live in `settings.json`; secrets
  live separately in `secrets.json`. Public payloads return
  `{settings, secretsSet, missingRequired}` and never expose secret values.
  Every write is validated against the declaring extension's manifest settings.
- **Storage layout:** packages under `<filesDir>/extensions/packages/` with
  `installed.json`, `registry.json`, and `registry_sync_state.json`; extension
  data under `<filesDir>/extension-data/<name>/`.
- **UI:** Settings → Extensions lists every extension with status/errors and
  enable/disable/uninstall controls; per-extension detail pages render settings
  generically (`string`, `text`, `password`, `number`, `boolean`, `select`,
  `button`), show capabilities/trust/package provenance, and support local
  package install plus registry refresh/install/update.
- **Provider routing:** calls route by manifest capability
  (`metadata_provider`, `download_provider`, `lyrics_provider`) with explicit
  track `source` first, then the legacy primary, then other matching providers.
  Exceptions and structured `{success:false}` results fall back; unsupported
  methods are skipped and cached per provider; repeated failures (default 3,
  cooldown 30 s) open a per-provider/capability circuit breaker. Apple Music is
  exempt from that breaker so its HTTP errors surface normally without a
  client-side cooldown. Successful maps/lists are recursively tagged with
  `source` when they carry an `id`, preserving existing labels such as lyrics
  source names.
- **Compatibility:** legacy `BackendClient` calls (`manifest()`, `settings()`,
  `initialize()`, `call()`) remain available, with settings keys routed to the
  extension that declares them. `file.download` keeps its progress-fraction
  callback and `{success:true, file_path}` / `{error:...}` result contract.

## Offline downloads (P1)

- **Queue & persistence:** `DownloadsManager` resolves `download_provider` →
  `getDownloadUrl` (source-routed, legacy fallback) and downloads directly on
  the Dart host so progress, pause/resume and cancellation are live. Metadata is
  stored atomically in `<filesDir>/downloads.json`; at most 2 tracks download
  concurrently. Interrupted `downloading` entries are repaired to `queued` on
  next launch, stale `.part` staging folders are removed, and missing completed
  files are marked failed. Storage per track and totals use the same
  `formatBytes` accounting shown in the UI.
- **Storage layout:** `<filesDir>/downloads/<safeKey>_<fnvHash>/` holds
  `audio.<ext>` for progressive streams, or `index.m3u8` + `seg_*`/`aux_*` for
  HLS. Downloads write into a `<dir>.part` staging folder and rename atomically
  on completion; failed/cancelled downloads clean staging and final files.
- **HLS localisation:** master playlists pick the highest-bandwidth variant,
  media playlists are rewritten with relative local segment/key/map names, and
  segments use up to 4 parallel workers. The localised playlist plays fully
  offline through `just_audio`'s `HlsAudioSource`.
- **Headers & redirects:** provider `StreamInfo.headers` (plus `User-Agent`) are
  applied to host requests with `Accept-Encoding: identity`; redirects are
  followed manually (max 5 hops), only `http`/`https` targets are allowed, and
  `Authorization`/`Cookie` are stripped on cross-origin hops.
- **DRM/DASH guard:** DRM-protected streams (including Amazon Music Widevine /
  `errorType: drm_protected`) and DASH streams are rejected before any network
  request with clear errors; they never become offline files or enter the temp
  stream cache.
- **UI:** Library → Downloads and Settings → Storage & data → Offline downloads
  open the offline library with summary counts/storage, Play offline, Retry
  failed and Clear all, plus per-track pause/resume/retry/cancel/remove and
  progress bars. Track 3-dot menus, song details, Now Playing's more sheet,
  album/playlist/collection screens (Download all) and Library quick actions
  queue/toggle downloads; song rows show live offline badges.
- **Offline playback:** the player prefers `DownloadsManager.getPlayable` over
  the temporary `SongCacheManager` and network, displays “Playing offline” /
  “Offline download” source labels, skips redundant temp-cache prefetch for
  completed downloads, and passes provider auth headers to streaming requests.

## Metadata, lyrics & tagging (P2)

- **Rich track metadata:** `Track` carries `albumArtist`, `trackNumber`,
  `discNumber`, `totalTracks`, `totalDiscs`, `releaseDate`, `genre`, `label`,
  `composer`, `copyright`, `explicit`, `comment`, `upc`, `appleMusicId`,
  `previewUrl`, `hiResCover` and field-level `metadataSources`. Extension
  payloads may use snake_case or camelCase keys; `mergeMissing` never
  overwrites existing values, and `withMetadataFrom` records provenance only
  for fields filled by another provider.
- **Metadata enrichment:** `MetadataService` asks the track's source extension
  for `getTrack` / `enrichTrack` first, then queries other enabled
  `metadata_provider` extensions via `searchTracks` (with `customSearch`
  fallback) and re-fetches matched candidates with `getTrack`. Matching uses an
  exact case-insensitive ISRC when both sides have one; otherwise normalized
  title + overlapping artist tokens + duration difference ≤5 s. Optional
  MusicBrainz fallback is off by default and can be enabled in Settings
  (“MusicBrainz metadata fallback”). `skipMetadataEnrichment` skips
  cross-provider and built-in fallbacks while still allowing the source's own
  hooks; `skipBuiltInFallback` suppresses built-in fallbacks. Results are cached
  under source-scoped keys (`source|id`) in
  `<filesDir>/metadata_cache.json`.
- **Lyrics resolution & cache:** `LyricsService` prefers exact lyrics from the
  track's own provider (`getLyrics` / `fetchLyrics`), then built-in Zarz
  (exact `appleMusicId` TTML/ELRC first, then iTunes title/artist lookup),
  lrc.red (ISRC), LRCLIB and lyrics.ovh; unless `skipBuiltInFallback` is set.
  Cross-extension lyrics providers and the legacy `getLyrics` chain remain the
  final fallback. Responses are sniffed and parsed at highest fidelity
  (TTML word/syllable/background/duet → enhanced LRC → plain), cached by
  source-scoped key in memory and under `<filesDir>/lyrics_cache/`, with
  in-flight dedupe and a short negative cache (`invalidateMiss` clears it after
  metadata enrichment). `toLrc()` preserves enhanced word timings when writing
  `<audio basename>.lrc` sidecars.
- **Post-download enrichment:** after a download is atomically finalized,
  `DownloadEnrichmentPipeline` enriches metadata, fetches lyrics, downloads
  cover art (`Accept-Encoding: identity`, 16 MiB cap, magic-byte MIME sniffing)
  to `cover.<ext>`, writes the `.lrc` sidecar, and embeds tags/cover/lyrics
  into progressive audio files. Each stage is timeout-bounded and best-effort;
  failures are recorded in `tagError` without failing the download. Enriched
  track fields, `tagged` / `embeddedCover` / `embeddedLyrics`, `coverFile` and
  `lyricsFile` are persisted in `downloads.json`; full directory bytes
  (audio + cover + sidecar) are counted for storage accounting. HLS downloads
  skip embedded tagging but keep metadata, cover and `.lrc` sidecar.
- **Embedded tagging (`lofty`):** Rust stateless FFI `ns3_tag_write_audio`
  accepts `{path, track, coverPath?, coverBase64?, coverMime?, lyrics?}` and
  writes FLAC/VorbisComments, MP3/ID3v2, M4A/MP4 `ilst` and Ogg/Opus tags.
  Cover MIME is sniffed from bytes (PNG/JPEG/GIF/BMP/TIFF) with fallback to
  `coverMime`; synced lyrics use `UnsyncLyrics` for ID3v2 and `Lyrics` for
  other tag formats. Every write copies to a sibling
  `.<name>.ns3tag-<pid>-<counter>.tmp` staging file, writes via
  `TaggedFile::save_to_path`, re-reads to verify title/cover, and atomically
  renames over the target; failures remove the temp file and leave the
  original download untouched. The Dart wrapper runs the FFI call in a
  short-lived isolate.
- **UI:** Song details show rich metadata, field-level provenance, metadata
  refresh, and offline tag/cover/lyrics status. Settings exposes the
  MusicBrainz fallback switch.
- **Extension contract:** providers can supply rich fields from `getTrack` /
  `enrichTrack` / `searchTracks`, and lyrics via `getLyrics` or `fetchLyrics`
  returning `{success, lyrics, source}`. The bundled `ns3-source` extension
  demonstrates these hooks (`getTrack`, `enrichTrack`, `fetchLyrics`).
- **Known gaps:** embedded tags are only written for progressive formats
  supported by `lofty` (FLAC/MP3/M4A/Ogg/Opus); HLS and unsupported containers
  fall back to metadata + cover + `.lrc` sidecar. Local-library single-file
  retagging is covered in P3; batch backfills are still not included.

## Library tools (P3)

- **Local scan & index:** `LocalLibraryService` scans Android MediaStore audio
  rows (`MainActivity.listDeviceAudio`; `file_path`, display name, size, MIME,
  genre, track/disc/year/composer/date fields, with API-30-guarded ISRC,
  album-artist, disc-number and track-total columns and seconds→milliseconds
  date conversion). Each readable file is enriched through the Rust `lofty`
  reader FFI `ns3_tag_read_audio` (`AudioTagger.readTags`), filling rich
  metadata, duration, bitrate/sample-rate/bit-depth/channels, embedded lyrics
  and cover bytes. Covers are magic-byte sniffed (PNG/JPEG/GIF/BMP/TIFF),
  cached under `<filesDir>/local_covers/` and referenced with `file://` URIs.
  The index persists atomically to `<filesDir>/local_library.json`; unchanged
  rows (same path/size/modified time and no prior error) are reused on
  incremental scans, while `forceTags` re-reads tags. Tag read failures keep
  the MediaStore metadata and record a per-file `tagError` instead of dropping
  the file. Local tracks use `source: 'local'`, `id: 'local:<contentUri>'` and
  `filePath`.
- **Device files UI:** Library → Device files scans with progress, shows local
  covers, rescans/re-reads tags, opens track actions (Edit tags, Refresh tags,
  Add to playlist, Play next), supports long-press tag editing and duplicate
  cleanup, and keeps `LibraryStore` copies updated after edits.
- **Duplicate cleanup (non-destructive):** `LibraryDedupService` groups items
  by exact normalized ISRC (case/separator-insensitive) first, then normalized
  title + primary artist + duration difference ≤5 s (or matching album when
  durations are missing), using union-find for transitive links. The UI
  recommends the richest keeper (ISRC, cover, local path, album, duration, rich
  metadata) and removes only library references via
  `LibraryStore.removeTracks`; audio files are never deleted.
- **Smart playlists:** `SmartPlaylist` / `SmartPlaylistRule` persist rules,
  match-all/any mode, sorting, direction and limit (1–1000). The pure evaluator
  supports text operators (`contains`, `not_contains`, `equals`, `starts_with`,
  `ends_with`, `matches`, empty checks), boolean flags (liked, downloaded,
  local, explicit), numeric stats (play/completed/skip counts, duration,
  release year) and day rules (`within`, `older_than`, `never`, `played`) in
  camelCase or snake_case field names. Eight built-in templates ship
  (Recently played, Most played, Never played, Forgotten favourites,
  Downloaded, Local files, Clean versions, Short songs); evaluation runs at
  render time against current library/download/local/play-stat state.
- **Listening stats:** `LibraryStats.compute` aggregates library/liked/local/
  downloaded counts, playlist/smart-playlist counts, total/completed plays,
  skips, unique played tracks, listening time, completion rate, top tracks,
  top artists (featured-artist aware), deduped genre counts and recent tracks;
  Library → Listening stats renders these summaries.
- **Playlist import/export:** `PlaylistTransferService` exports an NS3 JSON
  envelope or M3U/M3U8 with `#EXTINF` plus base64url `#NS3TRACK:` metadata
  lines under `<filesDir>/exports/playlists/` (atomic writes). Import parses
  NS3 JSON, raw track lists, M3U/M3U8 (`#PLAYLIST`, `#EXTINF`, `#NS3TRACK:`,
  `ns3://source/id`, local paths and `file://` URIs), matches known library
  tracks by id/source, path or normalized title-artist-duration, generates
  synthetic ids for unmatched imports and reports resolved/unresolved counts
  and malformed-line warnings. Playlist screens expose Import and Export
  actions; text can be copied via clipboard.
- **Backup & restore:** `BackupService` writes `ns3-backup` version 1 JSON
  under `<filesDir>/backups/` and supports copy/paste restore with merge or
  replace modes. Backups include library data (liked, recents, playlists,
  smart playlists, play stats, preferences), offline download metadata, the
  local scan index and non-secret `extension-data/<name>/settings.json`.
  Audio files, cached covers, `secrets.json` and logs are excluded. Restored
  downloads go through `DownloadsManager.restoreBackupEntries`, which pauses
  restored `queued`/`downloading` entries so no network transfer starts
  unexpectedly; merged settings keep existing keys while backup keys win.
- **Extension health & logs:** `BackendClient.healthReport` combines extension
  enabled/loaded state, startup errors, open provider circuits
  (`ProviderRouter.openCircuits`) and per-extension unsupported-method counts
  into healthy/degraded/disabled/failed entries with actionable details.
  Extensions screen shows the health card with Retry failed and Reset circuits
  actions. `AppLog` discovers every `extension-data/*/ns3.log`, reads bounded
  tails per extension, exports combined app + extension logs and clears them;
  the Logs screen uses dynamic per-extension tabs.
- **Local retagging:** `LocalLibraryService.retagFile` writes edited metadata,
  lyrics and the existing/new cover through `AudioTagger.writeTags` (Rust
  `ns3_tag_write_audio` temp-stage/verify/atomic-rename path), re-reads tags to
  refresh the local index and updates persisted library copies with
  `LibraryStore.updateTrack(overwrite: true)`. Single-file editing is exposed
  from Device files and local song details. Android scoped-storage denials are
  surfaced with a clear error dialog, leaving playback/index metadata intact.

## Tests

- `cd backend && cargo test` — manifest/settings/secrets, package format & trust
  tiers, registry fetch/cache/install (redirects, size cap, signed entries,
  by-id install, FFI envelopes), async Promise bridge, cancelable downloads,
  redirect allowlist and symlink sandbox, and `lofty` tagging read/write unit
  tests plus `ns3_tag_write_audio` / `ns3_tag_read_audio` FFI envelope tests
  (success, round-trip, temp cleanup, error envelopes).
- `cd app && flutter test` — model JSON/merge/provenance, metadata enrichment
  (source hooks, cross-provider match rules, skip flags, MusicBrainz opt-in,
  source-scoped cache/disk reload), lyrics pipeline (source provider, enhanced
  word-timing `.lrc`, disk cache, sidecar, fallbacks), download enrichment
  pipeline (cover sniffing/HTTP headers, sidecar, embedded tag result, HLS and
  cancellation/error isolation), post-processing persistence/accounting, plus
  the P1 `DownloadsManager` suite (progressive persistence, provider headers &
  identity encoding, redirect header stripping/limits/scheme guard, HLS
  localisation, DRM/DASH rejection, pause/resume, retry/remove/clear, repair,
  batch dedupe/concurrency and source-scoped keys), plus the P3 library-tools
  suite (local scan/tag merge/cover cache/incremental reuse/retag/import-export,
  duplicate grouping and keeper scoring, smart-playlist operators/sorting/
  templates, library stats, playlist JSON/M3U round-trip and file exports,
  backup merge/replace and offline entry restore, smart-playlist store CRUD,
  extension health/circuit diagnostics and multi-extension log discovery/
  export/clear).
- `tools/ffi_smoke` Dart checks (commands below) — legacy ABI, capability router
  (ordering, fallback, circuit breaker, source tagging), and multi-extension
  manager (isolates, settings/secrets, enable/disable, local/registry install,
  checksum/trust rejection, registry redirect/cache/update detection,
  uninstall + data wipe).

## Kaise kaam karta hai

1. Flutter boot par local `extensions/` package store load hota hai. Agar
   fresh install hai (koi extension installed nahi), to app official registry
   (`https://raw.githubusercontent.com/ns3app/ns3-extensions/main/registry.json`)
   se extensions download aur install karta hai; offline ho to cleanly boot ho
   jaata hai. Subsequent launches par app turant local cache se start hota hai
   aur background me registry updates sync karta hai. Manually uninstalled
   extensions `registry_sync_state.json` me record hote hain taaki woh dobara
   auto-install na hon. Har enabled extension apne alag Dart worker isolate me
   chalti hai, isliye ek extension ka failure baaki ko nahi rokta.
2. Rust helpers manifest, package/trust, settings/secrets aur registry validate
   karte hain. Extension worker isolate ke andar QuickJS sandbox me `index.js`
   chalti hai.
3. Extension `http`, `storage`, `file`, `log`, `utils`, `auth` etc. use karti hai -
   ye sab Rust host functions hain.
4. Flutter `dart:ffi` se Rust library call karta hai. QuickJS thread-safe nahi hai,
   isliye har extension ka runtime apne dedicated isolate me rehta hai aur UI
   isolate sirf JSON messages bhejta hai. Provider calls capability router se
   jaate hain (explicit track `source` -> legacy primary -> baaki matching
   providers).
5. Search results `source` provenance ke saath aate hain; track tap karne par
   `getDownloadUrl()` stream deta hai - pehle HLS audio playlist (chhote segments,
   reliable), warna progressive URL. `just_audio` use `HlsAudioSource` / URL se
   play karta hai.
6. Offline download par `DownloadsManager` wahi stream resolve karke file(s)
   app-private `downloads/` me save karta hai; HLS playlist/segments localise
   hote hain. Download complete hone par metadata enrich hota hai, cover aur
   `.lrc` sidecar save hote hain, aur progressive FLAC/MP3/M4A/Ogg file me
   `lofty` se tags/cover/lyrics embed kiye jaate hain. Playback par offline copy
   ko cache/network se pehle prefer kiya jata hai, isliye downloaded songs bina
   internet ke chalte hain.
7. Playback ke waqt metadata source provider se enrich hota hai (phir baaki
   metadata providers / optional MusicBrainz), aur lyrics source provider,
   Zarz (exact Apple Music id TTML/ELRC), lrc.red, LRCLIB aur lyrics.ovh ke
   cascade se source-scoped cache me resolve hote hain.
8. Library tools local MediaStore scan ko Rust `lofty` tag reader se enrich
   karke `local_library.json` me index karte hain; smart playlists rules render
   time par current library/download/local/play stats ke against evaluate hote
   hain, aur playlist/backup export-import app-private JSON/M3U files +
   clipboard ke through hota hai. Extension health provider circuit state,
   startup errors aur per-extension `ns3.log` diagnostics ko combine karta hai.

## Build (Rust backend)

Prerequisites: Rust, C compiler/clang, `libclang` (rquickjs bindgen ke liye).

```sh
cd backend
export LIBCLANG_PATH=/path/to/libclang
cargo build
cargo test
```

Real extension ke against end-to-end check:

```sh
cargo run --example probe -- ../../ns3-stream/ns3-stream.ns3ext /tmp/ns3-probe-data
```

Dart FFI layer checks (Flutter ke bina):

```sh
cd tools/ffi_smoke
dart pub get
# Legacy single-extension ABI smoke
dart run bin/main.dart ../../backend/target/release/libns3_core.so \
  ../../../ns3-stream/ns3-stream.ns3ext /tmp/ns3-dart-data
# P0.5 capability router: source order, fallback, breaker, source tagging
dart run bin/provider_router_smoke.dart
# P0.3–P0.7 multi-extension manager: isolate load, settings/secrets,
# enable/disable, registry cache/update/install, provider calls,
# local install/uninstall/data wipe
dart run bin/extension_manager_smoke.dart \
  ../../backend/target/debug/libns3_core.so ../../../ns3-extensions/packages
```

## Build Android APK

Prerequisites: Flutter SDK, Android SDK, Gradle wrapper (project me included),
Rust Android library (host Rust jahan `aarch64-linux-android` target ho).

1. Rust native library build karo aur jniLibs me daalo:

```sh
cd backend
cargo build --release
llvm-strip --strip-unneeded target/release/libns3_core.so -o /tmp/libns3_core.so
mkdir -p ../app/android/app/src/main/jniLibs/arm64-v8a
cp /tmp/libns3_core.so ../app/android/app/src/main/jniLibs/arm64-v8a/
```

2. Flutter APK build:

```sh
cd app
flutter pub get
flutter build apk --release
```

Output: `app/build/app/outputs/flutter-apk/app-release.apk`

### Shared owner Apple Music account build

Agar sab users ko ek hi owner Apple Music account se stream karna hai (per-user
sign-in ke bina), build ke waqt owner session inject karein:

1. Owner setup build (bina shared token) me Settings → ns3 Apple Music →
   Connect se apne Apple account se sign in karein, phir
   **Owner: Export Session for Shared Build** tap karein. Extension `1.1.3+`
   export me active developer token bhi shamil karta hai jab available ho.
   Ye app-private no-backup storage me `ns3-owner-secrets.json` likhta hai
   (public Downloads/MediaStore me nahi). Export message me dikhaya gaya path
   owner device ke local developer tooling se retrieve karke copy karein aur
   phir app-private file delete kar dein; ismein owner token hota hai.
2. Us file ko `app/owner_secrets.json` par copy karein (ya
   `app/owner_secrets.example.json` se manual banayein). File gitignored hai;
   token chat, logs ya public settings me share na karein. Developer token
   shamil karne se har user app launch par WebPlay token scraping kam hoti hai.
3. `cd app && flutter build apk --release --dart-define-from-file=owner_secrets.json`

Is build me `Connect` / `Reconnect` / owner export UI hide rehta hai aur sab
Apple streams bundled owner account se hote hain. Token expire hone par fresh
token ke saath naya APK build karna hoga. Note: APK ke andar bundled token
extract kiya ja sakta hai, isliye ye build sirf trusted distribution ke liye
use karein.

#### Rate limit aur account risk (zaroor padhein)

- Apple Media Services terms ke mutabik Individual membership par ek waqt me
  **1 device stream** aur Family membership par **max 6 devices** allowed hain.
  Ek owner account ko bahut se unrelated users ke saath share karna terms ke
  against hai; Apple account ko rate-limit/lock kar sakta hai, subscription
  cancel kar sakta hai, ya token revoke kar sakta hai. Client code is fundamental
  account risk ko khatam nahi kar sakta.
- Extension `1.1.3+` + native player + Dart player me Apple rate-limit
  cooldown ya client-side request lockout nahi hai: HTTP `429`/`403`/`503`
  jaise Apple errors normal error ki tarah surface hote hain aur agla request
  turant try ho sakta hai. Extension `1.1.3+` playback latency bhi kam karta
  hai: resolved Apple media playlist native player ko sirf memory me pass hota
  hai (master/media playlist dobara download nahi hoti), playback fast path
  par storefront/account lookup nahi hota, boot par developer token prewarm
  hota hai, aur native player ka start buffer 600ms hai. Apple credential
  hosts (`apple.com`, `itunes.com`, `mzstatic.com`) proxy routing bypass karke
  direct connect karte hain; preview fallback, proxy par `429` replay, Apple
  tracks ke liye background metadata/lyrics prefetch, aur shared build me
  direct Apple catalog lyrics lookups band hain. Storefront picker me common
  Apple Music storefronts (India, Australia, Canada, EU, LATAM, SEA, etc.)
  available hain, par playback still owner account/region entitlement par
  depend karta hai. Runtime streaming fully on-device hai, isliye devices ke
  beech global coordination nahi hota.
- Public/multi-user distribution ke liye per-user ya family accounts, ya
  properly licensed provider use karein. Shared-owner APK ko private/trusted
  aur chhote group tak seemit rakhein; token rotate hone par rebuild karna
  padega.
- Region/rights refusal (`failureType=3077` / `status=-1002`) permanent maana
  jata hai: native retries band rehte hain aur queue agla playable track try
  kar sakti hai. Apple Music preview playback disabled hai aur offline
  downloads/caching support nahi hai.

Notes:

- APK abhi **debug key** se signed hai; Play Store ke liye apna signing config
  `app/android/app/build.gradle.kts` me add karein.
- Sirf `arm64-v8a` native library packaged hai (phone ke liye).
- `path_provider_android` ko `2.2.23` par pin kiya hai (`dependency_overrides`)
  kyunki 2.3+ `jni` ke through native CMake build maangta hai.

## Limitations

- YouTube ke progressive (non-HLS) media URLs ab sirf pehla ~1 MiB serve karte hain
  (full playback SABR se hota hai). Isliye extension playback ke liye HLS audio
  rendition use karti hai; HLS available na ho to progressive fallback limited rahega.
- YouTube kabhi kabhi bot check lagata hai, jisse stream URL nahi milta. Tab app
  error dikhata hai; extension built-in fallback ke liye `skipBuiltInFallback: false`
  rakhti hai. `index.js` me `CLIENTS` ke versions update karne se usually fix hota hai.
- `signatureCipher` wale YouTube streams support nahi hain (sandbox me player JS
  decipher nahi ho sakta).
- Credentials and extension secrets app-private JSON files me store hote hain
  (`extension-data/<name>/secrets.json`); P0 me values redacted rehti hain,
  lekin Keystore encryption P4 tak pending hai.
- DRM-protected streams (jaise Amazon Music Widevine) aur DASH streams offline
  download ke liye reject hote hain; Widevine playback bhi just_audio me abhi
  supported nahi hai.
- Offline downloads app process ke andar execute hote hain (koi Android
  background download service nahi); app restart par interrupted entries queued
  ho kar attach par dobara start ho jaati hain. Pause/resume current track ko
  scratch se restart karta hai (byte-range partial resume nahi).
- Embedded tagging sirf progressive formats (FLAC/MP3/M4A/Ogg/Opus) ke liye
  hai; HLS downloads aur unsupported containers metadata + cover + `.lrc`
  sidecar par depend karte hain (embedded tags nahi). Local library ke liye
  single-file retagging available hai, lekin bulk/batch tag backfill abhi nahi
  hai.
- Android scoped storage (Android 11+) app-private folders ke bahar audio
  files me tag write block kar sakta hai; aise cases me ns3 clear error dikhata
  hai aur metadata/playback unchanged rehta hai.
- Duplicate cleanup non-destructive hai: sirf library references remove hote
  hain, original audio files delete nahi hote.
- Backup/restore JSON metadata-only hai (audio files, covers, extension
  secrets aur logs excluded); restore ke baad missing offline audio files load
  par failed mark hote hain, aur restored active downloads pause state me aate
  hain. Playlist/backup import-export clipboard + app-private directories use
  karta hai (Android file picker/share sheet plugin abhi nahi hai).
- MusicBrainz fallback default off hai aur simple title/artist query use karta
  hai; fuzzy matching ke liye extension metadata providers best hain.
- P0–P3 complete hain; Keystore encryption aur qobuz-web/signedSession@3
  compatibility future work hai.
- Unsupported `requiredRuntimeFeatures` load par clear error dete hain; legacy
  `qobuz-web` / `signedSession@3` compatibility abhi defer hai.
- `ffmpeg` post-processing is build me stub hai.
