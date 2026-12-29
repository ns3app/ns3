use std::{
    ffi::{CStr, CString, c_char},
    fs,
    io::{Read, Write},
    net::TcpListener,
    path::PathBuf,
    sync::atomic::{AtomicU64, Ordering},
    thread,
    time::{Duration, Instant},
};

use ns3_core::{
    ns3_free_string, ns3_pkg_inspect, ns3_pkg_install, ns3_pkg_list, ns3_pkg_set_enabled,
    ns3_pkg_uninstall, ns3_registry_cached, ns3_registry_fetch, ns3_registry_install,
    ns3_settings_read, ns3_settings_write, ns3_tag_read_audio, ns3_tag_write_audio,
};
use serde_json::{Value, json};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipWriter};

static COUNTER: AtomicU64 = AtomicU64::new(0);

fn temp_dir(name: &str) -> PathBuf {
    let unique = COUNTER.fetch_add(1, Ordering::Relaxed);
    let dir = std::env::temp_dir().join(format!("ns3-ffi-{name}-{}-{unique}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    dir
}

type FfiFn = unsafe extern "C" fn(*const c_char) -> *mut c_char;

fn call_ffi(function: FfiFn, args: Value) -> Value {
    let input = CString::new(args.to_string()).unwrap();
    let pointer = unsafe { function(input.as_ptr()) };
    assert!(!pointer.is_null(), "FFI returned null pointer");
    let text = unsafe { CStr::from_ptr(pointer) }
        .to_str()
        .unwrap()
        .to_string();
    unsafe { ns3_free_string(pointer) };
    serde_json::from_str(&text).expect("FFI envelope must be valid JSON")
}

fn build_zip(manifest: &Value, script: &str) -> Vec<u8> {
    let cursor = std::io::Cursor::new(Vec::new());
    let mut writer = ZipWriter::new(cursor);
    let options = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
    writer.start_file("manifest.json", options).unwrap();
    writer.write_all(manifest.to_string().as_bytes()).unwrap();
    writer.start_file("index.js", options).unwrap();
    writer.write_all(script.as_bytes()).unwrap();
    writer.finish().unwrap().into_inner()
}

#[test]
fn package_registry_and_settings_ffi_envelopes_work_end_to_end() {
    let dir = temp_dir("e2e");
    let extensions_dir = dir.join("extensions");
    let data_root = dir.join("extension-data");
    fs::create_dir_all(&extensions_dir).unwrap();
    fs::create_dir_all(&data_root).unwrap();

    let manifest = json!({
        "name": "ffi-ext",
        "displayName": "FFI Extension",
        "version": "1.0.0",
        "description": "ffi test",
        "author": "tester",
        "permissions": { "network": ["example.com"], "storage": true, "file": false },
        "type": ["metadata_provider"],
        "settings": [
            { "key": "greeting", "type": "string", "default": "hello", "required": true },
            { "key": "apiKey", "type": "string", "secret": true },
            { "key": "clear_cache", "type": "button", "action": "clearCache" }
        ]
    });
    let bytes = build_zip(
        &manifest,
        "registerExtension({ initialize: function (c) { return true; }, echo: function (v) { return v; }, clearCache: function () { return true; } });",
    );
    let package_path = dir.join("ffi-ext.ns3ext");
    fs::write(&package_path, &bytes).unwrap();

    // Inspect.
    let inspected = call_ffi(ns3_pkg_inspect, json!({ "path": package_path }));
    assert_eq!(inspected["ok"], true);
    assert_eq!(inspected["data"]["manifest"]["name"], "ffi-ext");
    assert_eq!(inspected["data"]["sha256"].as_str().unwrap().len(), 64);

    // Install with correct checksum.
    let sha = inspected["data"]["sha256"].as_str().unwrap().to_string();
    let installed = call_ffi(
        ns3_pkg_install,
        json!({
            "packagePath": package_path,
            "extensionsDir": extensions_dir,
            "expectedSha256": sha,
            "minTrust": "checksum",
            "source": "local"
        }),
    );
    assert_eq!(installed["ok"], true, "install failed: {installed}");
    assert_eq!(installed["data"]["updated"], false);
    assert_eq!(installed["data"]["extension"]["name"], "ffi-ext");
    assert_eq!(installed["data"]["extension"]["trust"], "checksum");
    assert_eq!(installed["data"]["extension"]["enabled"], true);

    // Bad checksum returns an error envelope and does not change anything.
    let rejected = call_ffi(
        ns3_pkg_install,
        json!({
            "packagePath": package_path,
            "extensionsDir": extensions_dir,
            "expectedSha256": "0".repeat(64),
            "minTrust": "checksum"
        }),
    );
    assert_eq!(rejected["ok"], false);
    assert!(
        rejected["error"]
            .as_str()
            .unwrap()
            .contains("checksum mismatch")
    );

    // List.
    let listed = call_ffi(ns3_pkg_list, json!({ "extensionsDir": extensions_dir }));
    assert_eq!(listed["ok"], true);
    assert_eq!(listed["data"]["extensions"].as_array().unwrap().len(), 1);
    assert_eq!(listed["data"]["extensions"][0]["name"], "ffi-ext");

    // Settings read defaults.
    let read = call_ffi(
        ns3_settings_read,
        json!({
            "extensionsDir": extensions_dir,
            "name": "ffi-ext",
            "dataRoot": data_root
        }),
    );
    assert_eq!(read["ok"], true, "settings read failed: {read}");
    assert_eq!(read["data"]["settings"]["greeting"], "hello");
    assert_eq!(read["data"]["secretsSet"], json!([]));
    assert_eq!(read["data"]["missingRequired"], json!([]));

    // Settings write: secret is stored but not echoed.
    let written = call_ffi(
        ns3_settings_write,
        json!({
            "extensionsDir": extensions_dir,
            "name": "ffi-ext",
            "dataRoot": data_root,
            "overrides": { "greeting": "hi", "apiKey": "top-secret" }
        }),
    );
    assert_eq!(written["ok"], true, "settings write failed: {written}");
    assert_eq!(written["data"]["settings"]["greeting"], "hi");
    assert!(written["data"]["settings"].get("apiKey").is_none());
    assert_eq!(written["data"]["secretsSet"], json!(["apiKey"]));

    let stored_secret = fs::read_to_string(data_root.join("ffi-ext/secrets.json")).unwrap();
    assert!(stored_secret.contains("top-secret"));
    let stored_public = fs::read_to_string(data_root.join("ffi-ext/settings.json")).unwrap();
    assert!(!stored_public.contains("top-secret"));

    // Invalid setting value is rejected through FFI.
    let bad = call_ffi(
        ns3_settings_write,
        json!({
            "extensionsDir": extensions_dir,
            "name": "ffi-ext",
            "dataRoot": data_root,
            "overrides": { "clear_cache": true }
        }),
    );
    assert_eq!(bad["ok"], false);

    // Disable/enable.
    let disabled = call_ffi(
        ns3_pkg_set_enabled,
        json!({ "extensionsDir": extensions_dir, "name": "ffi-ext", "enabled": false }),
    );
    assert_eq!(disabled["ok"], true);
    assert_eq!(disabled["data"]["enabled"], false);

    // Uninstall.
    let uninstalled = call_ffi(
        ns3_pkg_uninstall,
        json!({ "extensionsDir": extensions_dir, "name": "ffi-ext" }),
    );
    assert_eq!(uninstalled["ok"], true);
    assert_eq!(uninstalled["data"]["removed"], true);
    assert!(!extensions_dir.join("packages/ffi-ext.ns3ext").exists());

    let after = call_ffi(ns3_pkg_list, json!({ "extensionsDir": extensions_dir }));
    assert_eq!(after["data"]["extensions"].as_array().unwrap().len(), 0);

    // Empty registry cache.
    let cached = call_ffi(
        ns3_registry_cached,
        json!({ "extensionsDir": extensions_dir }),
    );
    assert_eq!(cached["ok"], true);
    assert!(cached["data"]["cache"].is_null());

    // Malformed arguments produce an error envelope, not a crash.
    let malformed = call_ffi(ns3_pkg_inspect, json!({ "path": 42 }));
    assert_eq!(malformed["ok"], false);
    assert!(malformed["error"].as_str().unwrap().contains("path"));

    let _ = fs::remove_dir_all(&dir);
}

fn serve_registry_and_package(
    listener: TcpListener,
    package_body: &[u8],
    registry_body: &[u8],
    expected_requests: usize,
) -> thread::JoinHandle<()> {
    let package_body = package_body.to_vec();
    let registry_body = registry_body.to_vec();
    thread::spawn(move || {
        listener.set_nonblocking(true).unwrap();
        let deadline = Instant::now() + Duration::from_secs(10);
        let mut served = 0;
        while served < expected_requests && Instant::now() < deadline {
            match listener.accept() {
                Ok((mut stream, _)) => {
                    let _ = stream.set_read_timeout(Some(Duration::from_secs(2)));
                    let mut request = Vec::new();
                    let mut buffer = [0u8; 2048];
                    while !request.windows(4).any(|window| window == b"\r\n\r\n") {
                        let count = stream.read(&mut buffer).unwrap_or(0);
                        if count == 0 {
                            break;
                        }
                        request.extend_from_slice(&buffer[..count]);
                    }
                    let head = String::from_utf8_lossy(&request);
                    let path = head
                        .lines()
                        .next()
                        .and_then(|line| line.split_whitespace().nth(1))
                        .unwrap_or("/");
                    let (status, body): (&str, &[u8]) = if path == "/registry.json" {
                        ("200 OK", &registry_body)
                    } else if path.ends_with(".ns3ext") {
                        ("200 OK", &package_body)
                    } else {
                        ("404 Not Found", b"")
                    };
                    let header = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/octet-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        body.len()
                    );
                    let _ = stream.write_all(header.as_bytes());
                    let _ = stream.write_all(body);
                    let _ = stream.flush();
                    served += 1;
                }
                Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                    thread::sleep(Duration::from_millis(5));
                }
                Err(_) => break,
            }
        }
    })
}

#[test]
fn registry_fetch_cache_and_install_ffi_envelopes_work() {
    let dir = temp_dir("registry");
    let extensions_dir = dir.join("extensions");
    fs::create_dir_all(&extensions_dir).unwrap();

    let manifest = json!({
        "name": "pkg-ext",
        "displayName": "Registry FFI Test",
        "version": "1.0.0",
        "description": "registry ffi test",
        "author": "tester",
        "permissions": { "network": ["example.com"], "storage": true, "file": false },
        "type": ["metadata_provider"]
    });
    let bytes = build_zip(
        &manifest,
        "registerExtension({ initialize: function () { return true; } });",
    );
    let sha = ns3_core::trust::sha256_hex(&bytes);

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let registry_url = format!("{base}/registry.json");
    let registry_body = json!({
        "schemaVersion": 1,
        "extensions": [
            {
                "id": "pkg-ext",
                "displayName": "Registry FFI Test",
                "version": "1.0.0",
                "url": format!("{base}/pkg-ext.ns3ext"),
                "sha256": sha
            }
        ]
    })
    .to_string()
    .into_bytes();
    let server = serve_registry_and_package(listener, &bytes, &registry_body, 2);

    let fetched = call_ffi(
        ns3_registry_fetch,
        json!({ "url": registry_url, "extensionsDir": extensions_dir }),
    );
    assert_eq!(fetched["ok"], true, "registry fetch failed: {fetched}");
    assert_eq!(fetched["data"]["url"], registry_url);
    let entry = fetched["data"]["index"]["extensions"][0].clone();
    assert_eq!(entry["id"], "pkg-ext");
    assert_eq!(entry["sha256"], sha);

    let cached = call_ffi(
        ns3_registry_cached,
        json!({ "extensionsDir": extensions_dir }),
    );
    assert_eq!(cached["ok"], true);
    assert_eq!(cached["data"]["cache"]["url"], registry_url);
    assert_eq!(
        cached["data"]["cache"]["index"]["extensions"][0]["id"],
        "pkg-ext"
    );

    let installed = call_ffi(
        ns3_registry_install,
        json!({
            "extensionsDir": extensions_dir,
            "registryUrl": registry_url,
            "entry": entry,
            "minTrust": "checksum"
        }),
    );
    assert_eq!(
        installed["ok"], true,
        "registry install failed: {installed}"
    );
    assert_eq!(installed["data"]["extension"]["name"], "pkg-ext");
    assert_eq!(installed["data"]["extension"]["source"], "registry");
    assert_eq!(installed["data"]["extension"]["trust"], "checksum");
    assert_eq!(installed["data"]["extension"]["registryUrl"], registry_url);
    server.join().unwrap();
    assert!(extensions_dir.join("packages/pkg-ext.ns3ext").exists());

    let listed = call_ffi(ns3_pkg_list, json!({ "extensionsDir": extensions_dir }));
    assert_eq!(listed["ok"], true);
    assert_eq!(listed["data"]["extensions"].as_array().unwrap().len(), 1);
    assert_eq!(listed["data"]["extensions"][0]["name"], "pkg-ext");

    // Non-localhost plain HTTP is rejected with an error envelope.
    let rejected = call_ffi(
        ns3_registry_fetch,
        json!({ "url": "http://example.com/registry.json" }),
    );
    assert_eq!(rejected["ok"], false);
    assert!(rejected["error"].as_str().unwrap().contains("https://"));

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn registry_install_by_id_unknown_and_signed_trust_envelopes_work() {
    let dir = temp_dir("registry-by-id");
    let extensions_dir = dir.join("extensions");
    fs::create_dir_all(&extensions_dir).unwrap();

    let manifest = json!({
        "name": "pkg-by-id",
        "displayName": "Registry By Id",
        "version": "1.0.0",
        "description": "registry by id test",
        "author": "tester",
        "permissions": { "network": ["example.com"], "storage": true, "file": false },
        "type": ["metadata_provider"]
    });
    let bytes = build_zip(
        &manifest,
        "registerExtension({ initialize: function () { return true; } });",
    );
    let sha = ns3_core::trust::sha256_hex(&bytes);

    // Resolve an entry by id from the registry URL, then download + install.
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let registry_url = format!("{base}/registry.json");
    let entry = json!({
        "id": "pkg-by-id",
        "displayName": "Registry By Id",
        "version": "1.0.0",
        "url": format!("{base}/pkg-by-id.ns3ext"),
        "sha256": sha
    });
    let registry_body = json!({
        "schemaVersion": 1,
        "extensions": [entry]
    })
    .to_string()
    .into_bytes();
    let server = serve_registry_and_package(listener, &bytes, &registry_body, 2);
    let installed = call_ffi(
        ns3_registry_install,
        json!({
            "extensionsDir": extensions_dir,
            "registryUrl": registry_url,
            "id": "pkg-by-id",
            "minTrust": "checksum"
        }),
    );
    assert_eq!(installed["ok"], true, "by-id install failed: {installed}");
    assert_eq!(installed["data"]["extension"]["name"], "pkg-by-id");
    assert_eq!(installed["data"]["extension"]["source"], "registry");
    assert_eq!(installed["data"]["extension"]["trust"], "checksum");
    assert_eq!(installed["data"]["extension"]["registryUrl"], registry_url);
    server.join().unwrap();

    // Unknown ids fail cleanly after fetching the registry.
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let unknown_registry_url = format!("{base}/registry.json");
    let registry_body = json!({
        "schemaVersion": 1,
        "extensions": [{
            "id": "pkg-by-id",
            "displayName": "Registry By Id",
            "version": "1.0.0",
            "url": format!("{base}/pkg-by-id.ns3ext"),
            "sha256": sha
        }]
    })
    .to_string()
    .into_bytes();
    let server = serve_registry_and_package(listener, &bytes, &registry_body, 1);
    let missing = call_ffi(
        ns3_registry_install,
        json!({
            "extensionsDir": extensions_dir,
            "registryUrl": unknown_registry_url,
            "id": "missing-ext"
        }),
    );
    assert_eq!(missing["ok"], false);
    assert!(
        missing["error"]
            .as_str()
            .unwrap()
            .contains("no entry `missing-ext`"),
        "unexpected error: {missing}"
    );
    server.join().unwrap();

    // The FFI passes minTrust through: unsigned packages cannot satisfy
    // signed trust and must not be installed.
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let signed_dir = dir.join("extensions-signed");
    let signed_entry = json!({
        "id": "pkg-by-id",
        "version": "1.0.0",
        "url": format!("{base}/pkg-by-id.ns3ext"),
        "sha256": sha
    });
    let server = serve_registry_and_package(listener, &bytes, b"", 1);
    let rejected = call_ffi(
        ns3_registry_install,
        json!({
            "extensionsDir": signed_dir,
            "registryUrl": "http://127.0.0.1/registry.json",
            "entry": signed_entry,
            "minTrust": "signed"
        }),
    );
    assert_eq!(rejected["ok"], false);
    assert!(
        rejected["error"]
            .as_str()
            .unwrap()
            .contains("below required minimum"),
        "unexpected error: {rejected}"
    );
    server.join().unwrap();
    assert!(!signed_dir.join("packages/pkg-by-id.ns3ext").exists());

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn tag_write_ffi_updates_audio_and_returns_error_envelope() {
    let dir = temp_dir("tagging");
    let source = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/assets/full_test.mp3");
    let target = dir.join("tagged.mp3");
    fs::copy(&source, &target).unwrap();

    let result = call_ffi(
        ns3_tag_write_audio,
        json!({
            "path": target,
            "track": {
                "name": "FFI Tagged Song",
                "artists": "FFI Artist",
                "album_name": "FFI Album",
                "album_artist": "FFI Album Artist",
                "track_number": 2,
                "total_tracks": 10,
                "disc_number": 1,
                "release_date": "2024-05-10",
                "genre": "Pop",
                "label": "FFI Label",
                "composer": "FFI Composer",
                "copyright": "© 2024 FFI",
                "comment": "Tagged over FFI",
                "isrc": "USRC12345678",
                "explicit": true
            },
            "coverBase64": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9Z9ZkAAAAASUVORK5CYII=",
            "coverMime": "image/png",
            "lyrics": "[00:01.00]<00:01.00>Hello <00:02.00>world"
        }),
    );
    assert_eq!(result["ok"], true, "tag write failed: {result}");
    assert_eq!(result["data"]["format"], "mp3");
    assert_eq!(result["data"]["tagType"], "id3v2");
    assert_eq!(result["data"]["hasCover"], true);
    assert_eq!(result["data"]["hasLyrics"], true);
    let fields = result["data"]["fields"].as_array().unwrap();
    assert!(fields.iter().any(|value| value == "title"));
    assert!(fields.iter().any(|value| value == "lyrics"));
    assert!(fields.iter().any(|value| value == "cover"));
    assert!(result["data"]["bytes"].as_u64().unwrap() > 0);
    assert_eq!(
        result["data"]["path"].as_str().unwrap(),
        target.to_string_lossy()
    );

    // No sibling staging files are left behind.
    let leftovers: Vec<_> = fs::read_dir(&dir)
        .unwrap()
        .filter_map(Result::ok)
        .map(|entry| entry.file_name().to_string_lossy().to_string())
        .filter(|name| name.contains("ns3tag-"))
        .collect();
    assert!(leftovers.is_empty(), "leftover temp files: {leftovers:?}");

    // The tagged file stays a valid MP3 container for subsequent writes.
    let verify = call_ffi(
        ns3_tag_write_audio,
        json!({
            "path": target,
            "track": { "name": "FFI Tagged Song", "artists": "FFI Artist" }
        }),
    );
    assert_eq!(verify["ok"], true, "verification write failed: {verify}");
    assert!(target.exists());

    // Missing required arguments produce a clean error envelope.
    let missing = call_ffi(
        ns3_tag_write_audio,
        json!({ "track": { "name": "No Path" } }),
    );
    assert_eq!(missing["ok"], false);
    assert!(
        missing["error"].as_str().unwrap().contains("`path`"),
        "unexpected error: {missing}"
    );

    // A nonexistent audio path errors without creating the file.
    let absent_path = dir.join("absent.mp3");
    let absent = call_ffi(
        ns3_tag_write_audio,
        json!({
            "path": absent_path,
            "track": { "name": "Missing" }
        }),
    );
    assert_eq!(absent["ok"], false);
    assert!(
        absent["error"].as_str().unwrap().contains("unavailable"),
        "unexpected error: {absent}"
    );
    assert!(!absent_path.exists());

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn tag_read_ffi_returns_metadata_and_error_envelopes() {
    let dir = temp_dir("tag-read");
    let source = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/assets/full_test.flac");
    let target = dir.join("read.flac");
    fs::copy(&source, &target).unwrap();

    let write = call_ffi(
        ns3_tag_write_audio,
        json!({
            "path": target,
            "track": {
                "name": "Readable Song",
                "artists": "Readable Artist",
                "album_name": "Readable Album",
                "genre": "Jazz",
                "isrc": "USRC99887766",
                "explicit": false
            },
            "coverBase64": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9Z9ZkAAAAASUVORK5CYII=",
            "lyrics": "[00:01.00] Read me"
        }),
    );
    assert_eq!(write["ok"], true, "write failed: {write}");

    let read = call_ffi(ns3_tag_read_audio, json!({ "path": target }));
    assert_eq!(read["ok"], true, "read failed: {read}");
    let data = &read["data"];
    assert_eq!(data["format"], "flac");
    assert_eq!(data["title"], "Readable Song");
    assert_eq!(data["artist"], "Readable Artist");
    assert_eq!(data["album"], "Readable Album");
    assert_eq!(data["genre"], "Jazz");
    assert_eq!(data["isrc"], "USRC99887766");
    assert_eq!(data["hasCover"], true);
    assert_eq!(data["hasLyrics"], true);
    assert!(!data["coverBase64"].as_str().unwrap().is_empty());
    assert!(data["durationMs"].as_u64().unwrap() > 0);

    let missing_arg = call_ffi(ns3_tag_read_audio, json!({}));
    assert_eq!(missing_arg["ok"], false);
    assert!(missing_arg["error"].as_str().unwrap().contains("path"));

    let absent = call_ffi(ns3_tag_read_audio, json!({ "path": dir.join("nope.flac") }));
    assert_eq!(absent["ok"], false);
    assert!(absent["error"].as_str().unwrap().contains("unavailable"));

    let _ = fs::remove_dir_all(&dir);
}
