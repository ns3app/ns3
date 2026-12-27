use std::{
    fs,
    io::{Read, Write},
    net::{TcpListener, TcpStream},
    path::Path,
    thread,
    time::Duration,
};

use ns3_core::ExtensionHost;
use serde_json::json;

fn write_extension(dir: &std::path::Path) -> std::path::PathBuf {
    let extension = dir.join("test-ext");
    fs::create_dir_all(&extension).unwrap();

    fs::write(
        extension.join("manifest.json"),
        r#"{
            "name": "test-ext",
            "displayName": "Test Extension",
            "version": "1.0.0",
            "description": "runtime test",
            "author": "tester",
            "permissions": { "network": ["example.com"], "storage": true, "file": true },
            "type": ["metadata_provider"],
            "settings": [{ "key": "greeting", "type": "string", "default": "hello" }]
        }"#,
    )
    .unwrap();

    fs::write(
        extension.join("index.js"),
        r#"
            var settings = {};
            function initialize(config) {
                settings = config || {};
                storage.set("booted", true);
                return true;
            }
            function cleanup() { storage.remove("booted"); }
            function searchTracks(query, limit) {
                return [{
                    id: "1",
                    name: query + " " + settings.greeting,
                    artists: "tester",
                    duration_ms: 1000,
                    images: ""
                }];
            }
            function echo(value) { return value; }
            function fail() { throw new Error("boom"); }
            function readConfig() {
                file.write("config.txt", "saved");
                return file.read("config.txt");
            }
            function tryEscape() {
                file.read("../escape.txt");
            }
            function parseParams() {
                var p = new URLSearchParams("token=abc=def==&k=v");
                return { token: p.get("token"), hasK: p.has("k") };
            }
            function clearCookies() {
                http.clearCookies();
                return true;
            }
            function localTime() { return gobackend.getLocalTime(); }
            function hash() {
                return {
                    md5: utils.md5("abc"),
                    sha256: utils.sha256("abc"),
                    hmac: utils.hmacSHA256("message", "key")
                };
            }
            registerExtension({
                initialize: initialize,
                cleanup: cleanup,
                searchTracks: searchTracks,
                echo: echo,
                fail: fail,
                readConfig: readConfig,
                tryEscape: tryEscape,
                parseParams: parseParams,
                clearCookies: clearCookies,
                localTime: localTime,
                hash: hash
            });
        "#,
    )
    .unwrap();

    extension
}

#[test]
fn loads_and_calls_extension() {
    let dir = std::env::temp_dir().join(format!("ns3-test-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let extension = write_extension(&dir);
    let data = dir.join("data");

    let mut host = ExtensionHost::load(&extension, &data).expect("load extension");
    assert_eq!(host.manifest().display_name, "Test Extension");
    assert_eq!(host.initialize_result(), &json!(true));

    let tracks = host
        .call("searchTracks", &[json!("song"), json!(5)])
        .expect("search");
    assert_eq!(tracks[0]["name"], json!("song hello"));

    // Settings overrides are persisted and applied to the extension.
    let result = host
        .initialize(json!({ "greeting": "hi" }))
        .expect("initialize");
    assert_eq!(result, json!(true));
    assert_eq!(host.settings()["greeting"], json!("hi"));
    let tracks = host
        .call("searchTracks", &[json!("song"), json!(5)])
        .expect("search");
    assert_eq!(tracks[0]["name"], json!("song hi"));

    let echo = host.call("echo", &[json!({ "a": 1 })]).expect("echo");
    assert_eq!(echo, json!({ "a": 1 }));

    let error = host.call("fail", &[]).expect_err("must fail");
    assert!(error.to_string().contains("boom"));

    let config = host.call("readConfig", &[]).expect("file api");
    assert_eq!(config, json!("saved"));

    let escape = host
        .call("tryEscape", &[])
        .expect_err("must reject traversal");
    assert!(escape.to_string().contains("outside sandbox"));

    let params = host.call("parseParams", &[]).expect("params");
    assert_eq!(params["token"], json!("abc=def=="));
    assert_eq!(params["hasK"], json!(true));

    let cleared = host.call("clearCookies", &[]).expect("clear cookies");
    assert_eq!(cleared, json!(true));

    let time = host.call("localTime", &[]).expect("local time");
    assert!(time.get("timestamp").is_some());

    let hashes = host.call("hash", &[]).expect("crypto");
    assert_eq!(hashes["md5"], json!("900150983cd24fb0d6963f7d28e17f72"));
    assert_eq!(
        hashes["sha256"],
        json!("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    );

    host.call("cleanup", &[]).expect("cleanup");
    drop(host);
    let _ = fs::remove_dir_all(&dir);
}

fn write_raw_extension(
    dir: &std::path::Path,
    folder: &str,
    manifest: &str,
    script: &str,
) -> std::path::PathBuf {
    let extension = dir.join(folder);
    fs::create_dir_all(&extension).unwrap();
    fs::write(extension.join("manifest.json"), manifest).unwrap();
    fs::write(extension.join("index.js"), script).unwrap();
    extension
}

#[test]
fn load_rejects_incompatible_or_invalid_manifests() {
    let dir = std::env::temp_dir().join(format!("ns3-compat-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let data = dir.join("data");

    let script = "registerExtension({ initialize: function () { return true; } });";

    let future = write_raw_extension(
        &dir,
        "future-ext",
        r#"{
            "name": "future-ext",
            "version": "1.0.0",
            "type": ["metadata_provider"],
            "minAppVersion": "5.6.0",
            "requiredRuntimeFeatures": ["signedSession@3", "sessionGrant@1"]
        }"#,
        script,
    );
    let error = ExtensionHost::load(&future, &data)
        .err()
        .expect("must reject unsupported feature")
        .to_string();
    assert!(error.contains("unsupported extension"), "got: {error}");
    assert!(error.contains("signedSession@3"), "got: {error}");

    let too_new = write_raw_extension(
        &dir,
        "too-new-ext",
        r#"{
            "name": "too-new-ext",
            "version": "1.0.0",
            "type": ["metadata_provider"],
            "minAppVersion": "99.0.0"
        }"#,
        script,
    );
    let error = ExtensionHost::load(&too_new, &data)
        .err()
        .expect("must reject newer app requirement")
        .to_string();
    assert!(error.contains("requires app version"), "got: {error}");

    let invalid = write_raw_extension(
        &dir,
        "invalid-ext",
        r#"{
            "name": "Bad Name",
            "version": "1.0.0",
            "type": ["metadata_provider"]
        }"#,
        script,
    );
    let error = ExtensionHost::load(&invalid, &data)
        .err()
        .expect("must reject invalid manifest")
        .to_string();
    assert!(error.contains("invalid manifest"), "got: {error}");

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn secret_settings_are_redacted_but_delivered_to_extension() {
    let dir = std::env::temp_dir().join(format!("ns3-secrets-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let data = dir.join("data");

    let extension = write_raw_extension(
        &dir,
        "secret-ext",
        r#"{
            "name": "secret-ext",
            "version": "1.0.0",
            "type": ["metadata_provider"],
            "settings": [
                { "key": "greeting", "type": "string", "default": "hello" },
                { "key": "apiKey", "type": "string", "secret": true, "default": "default-secret" },
                { "key": "requiredKey", "type": "string", "required": true }
            ]
        }"#,
        r#"
            var config = {};
            function initialize(next) { config = next || {}; return config; }
            function getConfig() { return config; }
            registerExtension({ initialize: initialize, getConfig: getConfig });
        "#,
    );

    let mut host = ExtensionHost::load(&extension, &data).expect("load extension");

    // Public settings omit the secret.
    let public = host.settings();
    assert_eq!(public["greeting"], json!("hello"));
    assert!(public.get("apiKey").is_none());
    assert!(public.get("requiredKey").is_none());

    // But the extension's initialize() received the effective config.
    let config = host.call("getConfig", &[]).unwrap();
    assert_eq!(config["apiKey"], json!("default-secret"));

    // Update both a public and a secret setting.
    let result = host
        .initialize(json!({ "greeting": "hi", "apiKey": "new-secret" }))
        .unwrap();
    assert_eq!(result["apiKey"], json!("new-secret"));
    let public = host.settings();
    assert_eq!(public["greeting"], json!("hi"));
    assert!(public.get("apiKey").is_none());

    let data_dir = data.join("secret-ext");
    let settings_text = fs::read_to_string(data_dir.join("settings.json")).unwrap();
    assert!(!settings_text.contains("new-secret"));
    let secrets_text = fs::read_to_string(data_dir.join("secrets.json")).unwrap();
    assert!(secrets_text.contains("new-secret"));

    // Invalid overrides are rejected before mutating state.
    let error = host
        .initialize(json!({ "unknownKey": 1 }))
        .unwrap_err()
        .to_string();
    assert!(error.contains("unknown setting"), "got: {error}");
    assert_eq!(host.settings()["greeting"], json!("hi"));

    let error = host
        .initialize(json!({ "greeting": 42 }))
        .unwrap_err()
        .to_string();
    assert!(error.contains("expects a string"), "got: {error}");

    drop(host);
    let _ = fs::remove_dir_all(&dir);
}

fn temp_root(name: &str) -> std::path::PathBuf {
    let dir = std::env::temp_dir().join(format!("ns3-{name}-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    dir
}

fn http_response(status: &str, headers: &[(&str, &str)], body: &[u8]) -> Vec<u8> {
    let mut response = format!(
        "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n",
        body.len()
    );
    for (key, value) in headers {
        response.push_str(&format!("{key}: {value}\r\n"));
    }
    response.push_str("\r\n");
    let mut bytes = response.into_bytes();
    bytes.extend_from_slice(body);
    bytes
}

fn read_request_path(stream: &mut TcpStream) -> String {
    let mut buffer = Vec::new();
    let mut chunk = [0u8; 4096];
    loop {
        match stream.read(&mut chunk) {
            Ok(0) => break,
            Ok(count) => {
                buffer.extend_from_slice(&chunk[..count]);
                if buffer.windows(4).any(|window| window == b"\r\n\r\n") {
                    break;
                }
            }
            Err(_) => break,
        }
    }
    let text = String::from_utf8_lossy(&buffer);
    text.lines()
        .next()
        .unwrap_or("")
        .split_whitespace()
        .nth(1)
        .unwrap_or("/")
        .to_string()
}

fn spawn_http_server<F>(requests: usize, handler: F) -> String
where
    F: Fn(&str) -> Vec<u8> + Send + 'static,
{
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = listener.local_addr().unwrap();
    thread::spawn(move || {
        for _ in 0..requests {
            let Ok((mut stream, _)) = listener.accept() else {
                break;
            };
            let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
            let path = read_request_path(&mut stream);
            let response = handler(&path);
            let _ = stream.write_all(&response);
            let _ = stream.flush();
        }
    });
    format!("http://{address}")
}

fn part_files(dir: &Path) -> Vec<String> {
    fs::read_dir(dir)
        .map(|entries| {
            entries
                .filter_map(|entry| entry.ok())
                .map(|entry| entry.file_name().to_string_lossy().into_owned())
                .filter(|name| name.ends_with(".part"))
                .collect()
        })
        .unwrap_or_default()
}

#[test]
fn async_promises_are_awaited_and_rejections_propagate() {
    let dir = temp_root("async");
    let data = dir.join("data");
    let extension = write_raw_extension(
        &dir,
        "async-ext",
        r#"{
            "name": "async-ext",
            "version": "1.0.0",
            "type": ["metadata_provider"],
            "permissions": { "storage": true, "file": true },
            "settings": [{ "key": "greeting", "type": "string", "default": "hello" }]
        }"#,
        r#"
            var settings = {};
            async function initialize(config) {
                await Promise.resolve();
                settings = config || {};
                return true;
            }
            async function asyncAdd(a, b) {
                var left = await Promise.resolve(a);
                var right = await new Promise(function (resolve) { resolve(b); });
                return left + right;
            }
            function chain() {
                return Promise.resolve(2)
                    .then(function (value) { return value * 5; })
                    .then(function (value) { return Promise.resolve(value + 1); });
            }
            async function resolveThenable() {
                return {
                    then: function (resolve) {
                        resolve("thenable-ok");
                    }
                };
            }
            async function asyncNothing() {
                await Promise.resolve();
            }
            async function rejectWithError() {
                await Promise.resolve();
                throw new Error("async boom");
            }
            function rejectPromise() {
                return Promise.reject(new Error("promise boom"));
            }
            function unresolved() {
                return new Promise(function () {});
            }
            function getSettings() { return settings; }
            function echo(value) { return value; }
            registerExtension({
                initialize: initialize,
                asyncAdd: asyncAdd,
                chain: chain,
                resolveThenable: resolveThenable,
                asyncNothing: asyncNothing,
                rejectWithError: rejectWithError,
                rejectPromise: rejectPromise,
                unresolved: unresolved,
                getSettings: getSettings,
                echo: echo
            });
        "#,
    );

    let mut host = ExtensionHost::load(&extension, &data).expect("load async extension");
    assert_eq!(host.initialize_result(), &json!(true));

    assert_eq!(
        host.call("asyncAdd", &[json!(4), json!(5)]).unwrap(),
        json!(9)
    );
    assert_eq!(host.call("chain", &[]).unwrap(), json!(11));
    assert_eq!(
        host.call("resolveThenable", &[]).unwrap(),
        json!("thenable-ok")
    );
    assert_eq!(host.call("asyncNothing", &[]).unwrap(), json!(null));
    assert_eq!(
        host.call("echo", &[json!({"a": 1})]).unwrap(),
        json!({"a": 1})
    );

    let error = host
        .call("rejectWithError", &[])
        .expect_err("async throw must reject")
        .to_string();
    assert!(error.contains("async boom"), "got: {error}");
    let error = host
        .call("rejectPromise", &[])
        .expect_err("rejected promise must fail")
        .to_string();
    assert!(error.contains("promise boom"), "got: {error}");
    let error = host
        .call("unresolved", &[])
        .expect_err("unresolved promise must fail fast")
        .to_string();
    assert!(error.contains("unresolved Promise"), "got: {error}");

    // Async initialize overrides still run through the promise bridge.
    assert_eq!(
        host.initialize(json!({ "greeting": "hi" })).unwrap(),
        json!(true)
    );
    assert_eq!(
        host.call("getSettings", &[]).unwrap()["greeting"],
        json!("hi")
    );

    // A rejected async initialize must not hang or break later calls.
    let rejected_init = write_raw_extension(
        &dir,
        "async-init-fail",
        r#"{
            "name": "async-init-fail",
            "version": "1.0.0",
            "type": ["metadata_provider"]
        }"#,
        r#"
            async function initialize() {
                await Promise.resolve();
                throw new Error("init boom");
            }
            function ping() { return "pong"; }
            registerExtension({ initialize: initialize, ping: ping });
        "#,
    );
    let host = ExtensionHost::load(&rejected_init, &data).expect("host still loads");
    let init_error = host.initialize_result()["error"].as_str().unwrap_or("");
    assert!(init_error.contains("init boom"), "got: {init_error}");
    assert_eq!(host.call("ping", &[]).unwrap(), json!("pong"));

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn file_download_reports_progress_and_cleans_partial_files() {
    let dir = temp_root("download");
    let data = dir.join("data");
    let body: Vec<u8> = (0..192 * 1024).map(|index| (index % 251) as u8).collect();
    let extension = write_raw_extension(
        &dir,
        "dl-ext",
        r#"{
            "name": "dl-ext",
            "version": "1.0.0",
            "type": ["metadata_provider"],
            "permissions": { "network": ["127.0.0.1"], "file": true, "storage": true }
        }"#,
        r#"
            function initialize() { return true; }
            function downloadProgress(url, path) {
                var calls = [];
                var result = file.download(url, path, {
                    headers: { "X-Download-Test": "yes" },
                    onProgress: function (received, total) {
                        calls.push([received, total]);
                    }
                });
                return { result: result, calls: calls };
            }
            function downloadCancel(url, path) {
                var calls = [];
                var error = null;
                try {
                    file.download(url, path, {
                        onProgress: function (received, total) {
                            calls.push([received, total]);
                            return false;
                        }
                    });
                } catch (e) {
                    error = String(e && e.message ? e.message : e);
                }
                return { error: error, calls: calls, exists: file.exists(path) };
            }
            function downloadAbort(url, path) {
                var controller = new AbortController();
                var calls = [];
                var error = null;
                var errorName = null;
                try {
                    file.download(url, path, {
                        signal: controller.signal,
                        onProgress: function (received, total) {
                            calls.push([received, total]);
                            controller.abort();
                        }
                    });
                } catch (e) {
                    error = String(e && e.message ? e.message : e);
                    errorName = e && e.name ? String(e.name) : null;
                }
                return { error: error, errorName: errorName, calls: calls, exists: file.exists(path) };
            }
            function downloadPreAborted(url, path) {
                var controller = new AbortController();
                controller.abort();
                var calls = 0;
                try {
                    file.download(url, path, {
                        signal: controller.signal,
                        onProgress: function () { calls++; }
                    });
                    return { ok: true, calls: calls };
                } catch (e) {
                    return { ok: false, error: String(e.message || e), errorName: e.name, calls: calls };
                }
            }
            function downloadSignalFlag(url, path) {
                try {
                    file.download(url, path, {
                        signal: { aborted: true },
                        onProgress: function () { return true; }
                    });
                    return { ok: true };
                } catch (e) {
                    return { ok: false, error: String(e.message || e), errorName: e.name };
                }
            }
            function downloadCallbackThrows(url, path) {
                try {
                    file.download(url, path, {
                        onProgress: function () { throw new Error("progress exploded"); }
                    });
                    return { ok: true };
                } catch (e) {
                    return { ok: false, error: String(e.message || e), exists: file.exists(path) };
                }
            }
            function ping() { return 42; }
            registerExtension({
                initialize: initialize,
                downloadProgress: downloadProgress,
                downloadCancel: downloadCancel,
                downloadAbort: downloadAbort,
                downloadPreAborted: downloadPreAborted,
                downloadSignalFlag: downloadSignalFlag,
                downloadCallbackThrows: downloadCallbackThrows,
                ping: ping
            });
        "#,
    );

    let host = ExtensionHost::load(&extension, &data).expect("load download extension");
    let data_dir = data.join("dl-ext");

    // Successful chunked download reports monotonic progress and writes content.
    let server_body = body.clone();
    let url = spawn_http_server(1, move |path| {
        assert_eq!(path, "/file");
        http_response("200 OK", &[], &server_body)
    });
    let result = host
        .call(
            "downloadProgress",
            &[json!(format!("{url}/file")), json!("out.bin")],
        )
        .unwrap();
    assert_eq!(result["result"]["success"], json!(true));
    let calls = result["calls"].as_array().unwrap();
    assert!(
        calls.len() >= 2,
        "expected multiple progress callbacks, got {calls:?}"
    );
    let mut previous = 0.0;
    for entry in calls {
        let received = entry[0].as_f64().unwrap();
        let total = entry[1].as_f64().unwrap();
        assert!(received > previous);
        previous = received;
        assert_eq!(total, body.len() as f64);
    }
    assert_eq!(previous, body.len() as f64);
    let saved = fs::read(data_dir.join("out.bin")).unwrap();
    assert_eq!(saved, body);
    assert!(part_files(&data_dir).is_empty());

    // Returning false from onProgress cancels and keeps a pre-existing file.
    fs::write(data_dir.join("existing.bin"), b"keep-me").unwrap();
    let cancel_body = body.clone();
    let url = spawn_http_server(1, move |_| http_response("200 OK", &[], &cancel_body));
    let result = host
        .call(
            "downloadCancel",
            &[json!(format!("{url}/file")), json!("existing.bin")],
        )
        .unwrap();
    assert!(
        result["error"].as_str().unwrap().contains("cancel"),
        "got: {result}"
    );
    assert_eq!(result["calls"].as_array().unwrap().len(), 1);
    assert_eq!(result["exists"], json!(true));
    assert_eq!(fs::read(data_dir.join("existing.bin")).unwrap(), b"keep-me");
    assert!(part_files(&data_dir).is_empty());

    // Cancellation of a fresh target removes the partial file entirely.
    let cancel_new_body = body.clone();
    let url = spawn_http_server(1, move |_| http_response("200 OK", &[], &cancel_new_body));
    let result = host
        .call(
            "downloadCancel",
            &[json!(format!("{url}/file")), json!("cancelled.bin")],
        )
        .unwrap();
    assert!(result["error"].as_str().unwrap().contains("cancel"));
    assert_eq!(result["exists"], json!(false));
    assert!(!data_dir.join("cancelled.bin").exists());
    assert!(part_files(&data_dir).is_empty());

    // AbortController.signal cancellation during progress.
    let abort_body = body.clone();
    let url = spawn_http_server(1, move |_| http_response("200 OK", &[], &abort_body));
    let result = host
        .call(
            "downloadAbort",
            &[json!(format!("{url}/file")), json!("aborted.bin")],
        )
        .unwrap();
    assert!(
        result["error"].as_str().unwrap().contains("cancel"),
        "got: {result}"
    );
    assert_eq!(result["errorName"], json!("AbortError"));
    assert!(!result["calls"].as_array().unwrap().is_empty());
    assert_eq!(result["exists"], json!(false));
    assert!(!data_dir.join("aborted.bin").exists());
    assert!(part_files(&data_dir).is_empty());

    // A pre-aborted signal fails before any network request.
    for method in ["downloadPreAborted", "downloadSignalFlag"] {
        let result = host
            .call(
                method,
                &[json!("http://127.0.0.1:1/never"), json!("never.bin")],
            )
            .unwrap();
        assert_eq!(result["ok"], json!(false), "got: {result}");
        assert!(
            result["error"].as_str().unwrap().contains("cancel"),
            "got: {result}"
        );
        assert_eq!(result["errorName"], json!("AbortError"));
        assert!(!data_dir.join("never.bin").exists());
    }

    // Callback exceptions propagate, clean up, and leave the JS context usable.
    let throw_body = body.clone();
    let url = spawn_http_server(1, move |_| http_response("200 OK", &[], &throw_body));
    let result = host
        .call(
            "downloadCallbackThrows",
            &[json!(format!("{url}/file")), json!("threw.bin")],
        )
        .unwrap();
    assert!(
        result["error"]
            .as_str()
            .unwrap()
            .contains("progress exploded"),
        "got: {result}"
    );
    assert_eq!(result["exists"], json!(false));
    assert!(!data_dir.join("threw.bin").exists());
    assert!(part_files(&data_dir).is_empty());
    assert_eq!(host.call("ping", &[]).unwrap(), json!(42));

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn extension_redirects_respect_network_allowlist_and_limits() {
    let dir = temp_root("redirects");
    let data = dir.join("data");
    let extension = write_raw_extension(
        &dir,
        "redirect-ext",
        r#"{
            "name": "redirect-ext",
            "version": "1.0.0",
            "type": ["metadata_provider"],
            "permissions": { "network": ["127.0.0.1"], "file": true, "storage": true }
        }"#,
        r#"
            function initialize() { return true; }
            function httpGet(url) {
                var response = http.get(url);
                return { status: response.status, ok: response.ok, body: response.body };
            }
            function downloadFile(url, path) {
                try {
                    var result = file.download(url, path, {});
                    return { ok: true, result: result };
                } catch (e) {
                    return { ok: false, error: String(e && e.message ? e.message : e) };
                }
            }
            registerExtension({
                initialize: initialize,
                httpGet: httpGet,
                downloadFile: downloadFile
            });
        "#,
    );

    let host = ExtensionHost::load(&extension, &data).expect("load redirect extension");
    let data_dir = data.join("redirect-ext");

    // Same-host redirects are followed for both http and file.download.
    let url = spawn_http_server(4, |path| match path {
        "/start" => http_response("302 Found", &[("Location", "/final")], b""),
        "/final" => http_response("200 OK", &[], b"redirect-ok"),
        _ => http_response("404 Not Found", &[], b"missing"),
    });
    let result = host
        .call("httpGet", &[json!(format!("{url}/start"))])
        .unwrap();
    assert_eq!(result["status"], json!(200));
    assert_eq!(result["body"], json!("redirect-ok"));
    let result = host
        .call(
            "downloadFile",
            &[json!(format!("{url}/start")), json!("redirected.bin")],
        )
        .unwrap();
    assert_eq!(result["ok"], json!(true), "got: {result}");
    assert_eq!(
        fs::read(data_dir.join("redirected.bin")).unwrap(),
        b"redirect-ok"
    );

    // Redirecting to a domain not in permissions.network is rejected.
    let url = spawn_http_server(2, |path| match path {
        "/start" => http_response(
            "302 Found",
            &[("Location", "http://localhost/blocked")],
            b"",
        ),
        _ => http_response("200 OK", &[], b"should-not-reach"),
    });
    let error = host
        .call("httpGet", &[json!(format!("{url}/start"))])
        .expect_err("redirect to disallowed domain must fail")
        .to_string()
        .to_lowercase();
    assert!(
        error.contains("disallowed") || error.contains("network access denied"),
        "got: {error}"
    );
    let result = host
        .call(
            "downloadFile",
            &[json!(format!("{url}/start")), json!("blocked.bin")],
        )
        .unwrap();
    assert_eq!(result["ok"], json!(false), "got: {result}");
    let error = result["error"].as_str().unwrap().to_lowercase();
    assert!(
        error.contains("disallowed") || error.contains("network access denied"),
        "got: {error}"
    );
    assert!(!data_dir.join("blocked.bin").exists());
    assert!(part_files(&data_dir).is_empty());

    // Redirects to unsupported schemes are rejected.
    let url = spawn_http_server(1, |_| {
        http_response("302 Found", &[("Location", "file:///etc/passwd")], b"")
    });
    let error = host
        .call("httpGet", &[json!(format!("{url}/start"))])
        .expect_err("redirect to file scheme must fail")
        .to_string()
        .to_lowercase();
    assert!(
        error.contains("scheme") || error.contains("redirect") || error.contains("url"),
        "got: {error}"
    );

    // Redirect loops are bounded.
    let url = spawn_http_server(11, |_| {
        http_response("302 Found", &[("Location", "/loop")], b"")
    });
    let error = host
        .call("httpGet", &[json!(format!("{url}/loop"))])
        .expect_err("redirect loop must fail")
        .to_string()
        .to_lowercase();
    assert!(
        error.contains("too many redirects") || error.contains("redirect"),
        "got: {error}"
    );

    let _ = fs::remove_dir_all(&dir);
}

#[cfg(unix)]
#[test]
fn file_sandbox_rejects_symlink_escapes() {
    use std::os::unix::fs::symlink;

    let dir = temp_root("symlink");
    let data = dir.join("data");
    let extension = write_raw_extension(
        &dir,
        "symlink-ext",
        r#"{
            "name": "symlink-ext",
            "version": "1.0.0",
            "type": ["metadata_provider"],
            "permissions": { "file": true, "storage": true }
        }"#,
        r#"
            function initialize() { return true; }
            function readPath(path) {
                try { return { ok: true, data: file.read(path) }; }
                catch (e) { return { ok: false, error: String(e.message || e) }; }
            }
            function writePath(path, content) {
                try { file.write(path, content); return { ok: true }; }
                catch (e) { return { ok: false, error: String(e.message || e) }; }
            }
            function deletePath(path) {
                try { file.delete(path); return { ok: true }; }
                catch (e) { return { ok: false, error: String(e.message || e) }; }
            }
            function existsPath(path) {
                try { return { ok: true, exists: file.exists(path) }; }
                catch (e) { return { ok: false, error: String(e.message || e) }; }
            }
            registerExtension({
                initialize: initialize,
                readPath: readPath,
                writePath: writePath,
                deletePath: deletePath,
                existsPath: existsPath
            });
        "#,
    );

    let host = ExtensionHost::load(&extension, &data).expect("load symlink extension");
    let data_dir = data.join("symlink-ext");
    let outside = dir.join("outside");
    fs::create_dir_all(&outside).unwrap();
    fs::write(outside.join("secret.txt"), "top-secret").unwrap();
    symlink(&outside, data_dir.join("escape")).unwrap();

    for path in ["escape/secret.txt", "escape/new.txt"] {
        let result = host.call("readPath", &[json!(path)]).unwrap();
        assert_eq!(result["ok"], json!(false), "path={path} result={result}");
        assert!(
            result["error"]
                .as_str()
                .unwrap()
                .contains("outside sandbox"),
            "got: {result}"
        );
    }
    let result = host
        .call("writePath", &[json!("escape/new.txt"), json!("bad")])
        .unwrap();
    assert_eq!(result["ok"], json!(false));
    assert!(!outside.join("new.txt").exists());
    let result = host
        .call("deletePath", &[json!("escape/secret.txt")])
        .unwrap();
    assert_eq!(result["ok"], json!(false));
    assert_eq!(
        fs::read_to_string(outside.join("secret.txt")).unwrap(),
        "top-secret"
    );
    let result = host
        .call(
            "readPath",
            &[json!(
                outside.join("secret.txt").to_string_lossy().to_string()
            )],
        )
        .unwrap();
    assert_eq!(result["ok"], json!(false));
    let result = host
        .call("existsPath", &[json!("escape/secret.txt")])
        .unwrap();
    assert_eq!(result["ok"], json!(false));

    // Symlinks that stay inside the sandbox remain usable.
    fs::create_dir_all(data_dir.join("nested")).unwrap();
    fs::write(data_dir.join("nested/inner.txt"), "inside-ok").unwrap();
    symlink(data_dir.join("nested"), data_dir.join("inside-link")).unwrap();
    let result = host
        .call("readPath", &[json!("inside-link/inner.txt")])
        .unwrap();
    assert_eq!(result["ok"], json!(true), "got: {result}");
    assert_eq!(result["data"], json!("inside-ok"));

    let _ = fs::remove_dir_all(&dir);
}
