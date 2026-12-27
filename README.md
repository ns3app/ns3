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
│   │   │   ├── player_controller.dart   Global player + queue + background
│   │   │   └── library_store.dart       Liked songs, recents, theme
│   │   ├── shell/app_shell.dart  Bottom navigation + mini player
│   │   ├── screens/              Home, Library, Downloads, Search, Settings,
│   │   │                         Extensions, player, collection, artist
│   │   └── widgets/              CoverArt, MiniPlayer, ExtensionSettingsForm,
│   │                             Download actions / offline badges
│   ├── assets/extensions/        Bundled ns3-stream, ns3-amazon-music,
│   │                             ns3-source packages (.ns3ext)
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

## Extension platform (P0)

- **Bundled extensions:** `ns3-stream` (v1.3.0), `ns3-amazon-music` (v1.0.0) and
  `ns3-source` (v1.0.0) install, enable and load independently. Each enabled
  extension runs in its own Dart worker isolate; a failure in one does not take
  down the others.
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
  `installed.json`; bundled staging under `<filesDir>/bundled-extensions/`;
  extension data under `<filesDir>/extension-data/<name>/`.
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
  cooldown 30 s) open a per-provider/capability circuit breaker. Successful
  maps/lists are recursively tagged with `source` when they carry an `id`,
  preserving existing labels such as lyrics source names.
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

## Tests

- `cd backend && cargo test` — manifest/settings/secrets, package format & trust
  tiers, registry fetch/cache/install (redirects, size cap, signed entries,
  by-id install, FFI envelopes), async Promise bridge, cancelable downloads,
  redirect allowlist and symlink sandbox.
- `cd app && flutter test` — model header parsing plus `DownloadsManager`
  tests: progressive persistence, provider headers & identity encoding,
  same/cross-origin redirect header stripping, redirect limits/scheme guard,
  HLS variant selection + local playlist/key/map/segment rewriting + missing
  segment invalidation, DRM/DASH rejection, pause/resume, retry/remove/clear,
  load repair, batch dedupe/concurrency and source-scoped cache keys.
- `tools/ffi_smoke` Dart checks (commands below) — legacy ABI, capability router
  (ordering, fallback, circuit breaker, source tagging), and multi-extension
  manager (isolates, settings/secrets, enable/disable, local/registry install,
  checksum/trust rejection, registry redirect/cache/update detection,
  uninstall + data wipe).

## Kaise kaam karta hai

1. Flutter boot par teeno bundled packages (`ns3-stream`,
   `ns3-amazon-music`, `ns3-source`) `bundled-extensions/` me refresh hote hain
   aur package store me install/update hote hain; installed/enabled state aur
   settings preserve rehti hain. Har enabled extension apne alag Dart worker
   isolate me chalti hai, isliye ek extension ka failure baaki ko nahi rokta.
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
   hote hain. Playback par offline copy ko cache/network se pehle prefer kiya
   jata hai, isliye downloaded songs bina internet ke chalte hain.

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
  ../../backend/target/debug/libns3_core.so ../../app/assets/extensions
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
- P1 ke baad P2 (metadata enrichment/lyrics) aur P3 (library tools) pending
  hain.
- Unsupported `requiredRuntimeFeatures` load par clear error dete hain; legacy
  `qobuz-web` / `signedSession@3` compatibility abhi defer hai.
- `ffmpeg` post-processing is build me stub hai.
