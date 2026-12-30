use std::{
    fs,
    io::{Read, Write},
    net::TcpListener,
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
};

use base64::{Engine as _, engine::general_purpose::STANDARD as B64};
use ed25519_dalek::{Signer, SigningKey};
use ns3_core::package::{
    self, InstallRequest, InstallSource, InstalledStore, MAX_MANIFEST_BYTES, install_package,
};
use ns3_core::registry::{self, MAX_REGISTRY_BYTES, RegistryEntry, RegistryIndex};
use ns3_core::trust::{self, TrustTier};
use serde_json::{Value, json};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipWriter};

static COUNTER: AtomicU64 = AtomicU64::new(0);

fn temp_dir(name: &str) -> PathBuf {
    let unique = COUNTER.fetch_add(1, Ordering::Relaxed);
    let dir = std::env::temp_dir().join(format!(
        "ns3-package-{name}-{}-{unique}",
        std::process::id()
    ));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    dir
}

fn manifest_value(name: &str, version: &str) -> Value {
    json!({
        "name": name,
        "displayName": "Package Test",
        "version": version,
        "description": "test package",
        "author": "tester",
        "permissions": { "network": ["example.com"], "storage": true, "file": true },
        "type": ["metadata_provider"],
        "settings": [
            { "key": "apiBase", "label": "API Base", "type": "string", "default": "https://example.com" },
            { "key": "token", "label": "Token", "type": "string", "secret": true },
            { "key": "clear_cache", "label": "Clear", "type": "button", "action": "clearCache" }
        ]
    })
}

fn script_bytes() -> Vec<u8> {
    br#"
        registerExtension({
            initialize: function (config) { return true; },
            echo: function (value) { return value; },
            clearCache: function () { return true; }
        });
    "#
    .to_vec()
}

fn build_zip(manifest: &Value, script: &[u8]) -> Vec<u8> {
    build_zip_entries(&[
        ("manifest.json", manifest.to_string().as_bytes()),
        ("index.js", script),
    ])
}

fn build_zip_entries(entries: &[(&str, &[u8])]) -> Vec<u8> {
    let cursor = std::io::Cursor::new(Vec::new());
    let mut writer = ZipWriter::new(cursor);
    let options = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
    for (name, content) in entries {
        writer.start_file(*name, options).unwrap();
        writer.write_all(content).unwrap();
    }
    writer.finish().unwrap().into_inner()
}

fn build_zip_stored(entries: &[(&str, &[u8])]) -> Vec<u8> {
    let cursor = std::io::Cursor::new(Vec::new());
    let mut writer = ZipWriter::new(cursor);
    let options = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
    for (name, content) in entries {
        writer.start_file(*name, options).unwrap();
        writer.write_all(content).unwrap();
    }
    writer.finish().unwrap().into_inner()
}

fn write_file(path: &Path, bytes: &[u8]) {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).unwrap();
    }
    fs::write(path, bytes).unwrap();
}

fn signing_key() -> SigningKey {
    SigningKey::from_bytes(&[7u8; 32])
}

fn public_key_b64(key: &SigningKey) -> String {
    B64.encode(key.verifying_key().to_bytes())
}

#[test]
fn inspects_zip_packages_and_directories() {
    let dir = temp_dir("inspect");
    let manifest = manifest_value("pkg-ext", "1.0.0");
    let bytes = build_zip(&manifest, &script_bytes());
    let package_path = dir.join("pkg-ext.ns3ext");
    write_file(&package_path, &bytes);

    let inspected = package::inspect_package(&package_path).unwrap();
    assert_eq!(inspected.manifest.name, "pkg-ext");
    assert_eq!(inspected.manifest.version, "1.0.0");
    assert_eq!(inspected.sha256, trust::sha256_hex(&bytes));
    assert_eq!(inspected.manifest_size, manifest.to_string().len());
    assert_eq!(inspected.script_size, script_bytes().len());

    // Development directory packages are inspectable too.
    let dev_dir = dir.join("dev-ext");
    write_file(
        &dev_dir.join("manifest.json"),
        manifest.to_string().as_bytes(),
    );
    write_file(&dev_dir.join("index.js"), &script_bytes());
    let inspected_dir = package::inspect_package(&dev_dir).unwrap();
    assert_eq!(inspected_dir.manifest.name, "pkg-ext");
    assert_eq!(inspected_dir.sha256.len(), 64);

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn rejects_unsafe_entries_duplicates_and_bad_manifests() {
    let dir = temp_dir("reject");
    let manifest = manifest_value("pkg-ext", "1.0.0");

    let cases: Vec<(&str, Vec<u8>, &str)> = vec![
        (
            "extra",
            build_zip_entries(&[
                ("manifest.json", manifest.to_string().as_bytes()),
                ("index.js", &script_bytes()),
                ("assets/evil.txt", b"extra"),
            ]),
            "unexpected entry",
        ),
        (
            "traversal",
            build_zip_entries(&[
                ("../manifest.json", manifest.to_string().as_bytes()),
                ("index.js", &script_bytes()),
            ]),
            "unsafe archive entry",
        ),
        (
            "absolute",
            build_zip_entries(&[
                ("/manifest.json", manifest.to_string().as_bytes()),
                ("index.js", &script_bytes()),
            ]),
            "unsafe archive entry",
        ),
        (
            "backslash",
            build_zip_entries(&[
                ("..\\manifest.json", manifest.to_string().as_bytes()),
                ("index.js", &script_bytes()),
            ]),
            "unsafe archive entry",
        ),
        (
            "missing-index",
            build_zip_entries(&[("manifest.json", manifest.to_string().as_bytes())]),
            "missing index.js",
        ),
    ];

    for (name, bytes, expected) in cases {
        let path = dir.join(format!("{name}.ns3ext"));
        write_file(&path, &bytes);
        let error = package::inspect_package(&path).unwrap_err().to_string();
        assert!(
            error.contains(expected),
            "case {name}: expected `{expected}` in `{error}`"
        );
    }

    // Invalid manifest content.
    let mut bad_manifest = manifest.clone();
    bad_manifest["name"] = json!("Bad Name");
    let path = dir.join("bad-name.ns3ext");
    write_file(&path, &build_zip(&bad_manifest, &script_bytes()));
    let error = package::inspect_package(&path).unwrap_err().to_string();
    assert!(error.contains("manifest"), "got: {error}");

    // Oversized manifest (declared size above limit, stored so ratio check not triggered).
    let big_manifest = vec![b' '; MAX_MANIFEST_BYTES + 1];
    let path = dir.join("big-manifest.ns3ext");
    write_file(
        &path,
        &build_zip_stored(&[
            ("manifest.json", &big_manifest),
            ("index.js", &script_bytes()),
        ]),
    );
    let error = package::inspect_package(&path).unwrap_err().to_string();
    assert!(error.contains("too large"), "got: {error}");

    // Zip bomb style compression ratio.
    let zeros = vec![b'a'; 1024 * 1024];
    let path = dir.join("ratio.ns3ext");
    write_file(
        &path,
        &build_zip_entries(&[
            ("manifest.json", manifest.to_string().as_bytes()),
            ("index.js", &zeros),
        ]),
    );
    let error = package::inspect_package(&path).unwrap_err().to_string();
    assert!(error.contains("compression ratio"), "got: {error}");

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn unsupported_runtime_features_install_but_fail_compatibility() {
    let dir = temp_dir("runtime-features");
    let extensions_dir = dir.join("extensions");
    let mut manifest = manifest_value("future-ext", "1.0.0");
    manifest["requiredRuntimeFeatures"] = json!(["signedSession@3"]);
    let bytes = build_zip(&manifest, &script_bytes());
    let path = dir.join("future-ext.ns3ext");
    write_file(&path, &bytes);
    let sha = trust::sha256_hex(&bytes);

    // Structural validation passes at install time so store/UI can report the
    // incompatibility clearly instead of treating the archive as corrupt.
    let outcome = install_package(InstallRequest {
        package_path: &path,
        extensions_dir: &extensions_dir,
        expected_sha256: Some(&sha),
        signature: None,
        download_url: "",
        public_keys: &[],
        min_trust: TrustTier::Checksum,
        source: InstallSource::Local,
        registry_url: None,
        expected_name: Some("future-ext"),
        expected_version: Some("1.0.0"),
        enabled: None,
    })
    .unwrap();
    assert_eq!(outcome.extension.name, "future-ext");
    assert!(extensions_dir.join("packages/future-ext.ns3ext").exists());

    let error = outcome
        .extension
        .manifest
        .ensure_compatible(
            ns3_core::version::DEFAULT_APP_VERSION,
            ns3_core::SUPPORTED_RUNTIME_FEATURES,
        )
        .unwrap_err();
    assert_eq!(error.code(), "unsupported_feature");
    assert!(error.to_string().contains("signedSession@3"));
}

#[test]
fn registry_url_policy_and_feature_fields_are_validated() {
    for allowed in [
        "https://example.com/registry.json",
        "http://localhost:8080/registry.json",
        "http://127.0.0.1:8080/registry.json",
        "http://[::1]:8080/registry.json",
    ] {
        assert!(
            registry::validate_fetch_url(allowed).is_ok(),
            "expected allowed URL: {allowed}"
        );
    }
    for rejected in [
        "http://example.com/registry.json",
        "http://10.0.0.1/registry.json",
        "ftp://example.com/registry.json",
        "file:///etc/passwd",
        "https://user:pass@example.com/registry.json",
        "not a url",
    ] {
        assert!(
            registry::validate_fetch_url(rejected).is_err(),
            "expected rejected URL: {rejected}"
        );
    }

    let mut good = valid_registry();
    good["extensions"][0]["requiredRuntimeFeatures"] = json!(["http@1", "storage@1"]);
    registry::parse_registry(good.to_string().as_bytes()).unwrap();

    let mut bad = valid_registry();
    bad["extensions"][0]["requiredRuntimeFeatures"] = json!([123]);
    assert!(registry::parse_registry(bad.to_string().as_bytes()).is_err());

    let mut bad = valid_registry();
    bad["extensions"][0]["requiredRuntimeFeatures"] = json!("http@1");
    assert!(registry::parse_registry(bad.to_string().as_bytes()).is_err());
}

#[test]
fn installs_updates_persists_and_uninstalls_with_trust_tiers() {
    let dir = temp_dir("install");
    let extensions_dir = dir.join("extensions");
    let packages = dir.join("packages-src");

    let v1 = build_zip(&manifest_value("pkg-ext", "1.0.0"), &script_bytes());
    let v1_path = packages.join("pkg-ext-1.0.0.ns3ext");
    write_file(&v1_path, &v1);
    let v1_sha = trust::sha256_hex(&v1);

    // Unverified local install.
    let outcome = install_package(InstallRequest {
        package_path: &v1_path,
        extensions_dir: &extensions_dir,
        expected_sha256: None,
        signature: None,
        download_url: "",
        public_keys: &[],
        min_trust: TrustTier::Unverified,
        source: InstallSource::Local,
        registry_url: None,
        expected_name: None,
        expected_version: None,
        enabled: None,
    })
    .unwrap();
    assert!(!outcome.updated);
    assert_eq!(outcome.extension.name, "pkg-ext");
    assert_eq!(outcome.extension.trust, TrustTier::Unverified);
    assert_eq!(outcome.extension.source, InstallSource::Local);
    assert!(outcome.extension.enabled);
    let installed_package = outcome.extension.package_path(&extensions_dir);
    assert!(installed_package.exists());
    assert_eq!(fs::read(&installed_package).unwrap(), v1);

    let store = InstalledStore::load(&extensions_dir).unwrap();
    assert_eq!(store.entries().len(), 1);
    assert_eq!(store.get("pkg-ext").unwrap().version, "1.0.0");

    // Disable, then update with checksum trust; enabled state is preserved.
    let disabled = package::set_extension_enabled(&extensions_dir, "pkg-ext", false).unwrap();
    assert!(!disabled.enabled);

    // Checksum mismatch is rejected and leaves the installed package untouched.
    let v2 = build_zip(&manifest_value("pkg-ext", "1.1.0"), &script_bytes());
    let v2_path = packages.join("pkg-ext-1.1.0.ns3ext");
    write_file(&v2_path, &v2);
    let bad_request = InstallRequest {
        package_path: &v2_path,
        extensions_dir: &extensions_dir,
        expected_sha256: Some("0000000000000000000000000000000000000000000000000000000000000000"),
        signature: None,
        download_url: "",
        public_keys: &[],
        min_trust: TrustTier::Checksum,
        source: InstallSource::Local,
        registry_url: None,
        expected_name: None,
        expected_version: None,
        enabled: None,
    };
    let error = install_package(bad_request).unwrap_err().to_string();
    assert!(error.contains("checksum mismatch"), "got: {error}");
    assert_eq!(fs::read(&installed_package).unwrap(), v1);

    // Trust minimum enforcement.
    let request = InstallRequest {
        package_path: &v2_path,
        extensions_dir: &extensions_dir,
        expected_sha256: None,
        signature: None,
        download_url: "",
        public_keys: &[],
        min_trust: TrustTier::Signed,
        source: InstallSource::Local,
        registry_url: None,
        expected_name: None,
        expected_version: None,
        enabled: None,
    };
    let error = install_package(request).unwrap_err().to_string();
    assert!(error.contains("below required minimum"), "got: {error}");

    // Expected name/version mismatch rejects the package.
    let request = InstallRequest {
        package_path: &v2_path,
        extensions_dir: &extensions_dir,
        expected_sha256: Some(&v1_sha),
        signature: None,
        download_url: "",
        public_keys: &[],
        min_trust: TrustTier::Unverified,
        source: InstallSource::Local,
        registry_url: None,
        expected_name: Some("other-ext"),
        expected_version: None,
        enabled: None,
    };
    assert!(install_package(request).is_err());

    // Valid checksummed update.
    let v2_sha = trust::sha256_hex(&v2);
    let outcome = install_package(InstallRequest {
        package_path: &v2_path,
        extensions_dir: &extensions_dir,
        expected_sha256: Some(&v2_sha),
        signature: None,
        download_url: "",
        public_keys: &[],
        min_trust: TrustTier::Checksum,
        source: InstallSource::Local,
        registry_url: None,
        expected_name: Some("pkg-ext"),
        expected_version: Some("1.1.0"),
        enabled: None,
    })
    .unwrap();
    assert!(outcome.updated);
    assert_eq!(outcome.previous_version.as_deref(), Some("1.0.0"));
    assert_eq!(outcome.extension.version, "1.1.0");
    assert_eq!(outcome.extension.trust, TrustTier::Checksum);
    assert!(!outcome.extension.enabled);
    assert_eq!(fs::read(&installed_package).unwrap(), v2);

    // Uninstall removes the package file and record.
    let removed = package::uninstall_package(&extensions_dir, "pkg-ext")
        .unwrap()
        .unwrap();
    assert_eq!(removed.name, "pkg-ext");
    assert!(!installed_package.exists());
    assert!(
        InstalledStore::load(&extensions_dir)
            .unwrap()
            .entries()
            .is_empty()
    );

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn signed_packages_verify_with_trusted_keys() {
    let dir = temp_dir("signed");
    let extensions_dir = dir.join("extensions");
    let bytes = build_zip(&manifest_value("signed-ext", "2.0.0"), &script_bytes());
    let path = dir.join("signed-ext.ns3ext");
    write_file(&path, &bytes);
    let sha = trust::sha256_hex(&bytes);
    let url = "https://example.com/signed-ext.ns3ext";
    let payload = trust::signing_payload("signed-ext", "2.0.0", &sha, url);

    let key = signing_key();
    let signature = B64.encode(key.sign(payload.as_bytes()).to_bytes());
    let public_key = public_key_b64(&key);
    let wrong_key = public_key_b64(&SigningKey::from_bytes(&[9u8; 32]));

    // Wrong key fails.
    let request = InstallRequest {
        package_path: &path,
        extensions_dir: &extensions_dir,
        expected_sha256: Some(&sha),
        signature: Some(&signature),
        download_url: url,
        public_keys: &[wrong_key.clone()],
        min_trust: TrustTier::Signed,
        source: InstallSource::Local,
        registry_url: None,
        expected_name: None,
        expected_version: None,
        enabled: None,
    };
    let error = install_package(request).unwrap_err().to_string();
    assert!(
        error.contains("signature verification failed"),
        "got: {error}"
    );

    // Tampered signature fails.
    let mut tampered = B64.decode(&signature).unwrap();
    tampered[0] ^= 0xff;
    let tampered = B64.encode(tampered);
    let request = InstallRequest {
        package_path: &path,
        extensions_dir: &extensions_dir,
        expected_sha256: Some(&sha),
        signature: Some(&tampered),
        download_url: url,
        public_keys: &[public_key.clone()],
        min_trust: TrustTier::Signed,
        source: InstallSource::Local,
        registry_url: None,
        expected_name: None,
        expected_version: None,
        enabled: None,
    };
    assert!(install_package(request).is_err());

    // Signed with key prefix also accepted.
    let prefixed = format!("ed25519:{public_key}");
    let request = InstallRequest {
        package_path: &path,
        extensions_dir: &extensions_dir,
        expected_sha256: Some(&sha),
        signature: Some(&signature),
        download_url: url,
        public_keys: &[prefixed],
        min_trust: TrustTier::Signed,
        source: InstallSource::Local,
        registry_url: None,
        expected_name: None,
        expected_version: None,
        enabled: None,
    };
    let outcome = install_package(request).unwrap();
    assert_eq!(outcome.extension.trust, TrustTier::Signed);
    assert_eq!(
        outcome.extension.signature.as_deref(),
        Some(signature.as_str())
    );

    // Payload binds download URL: changing it invalidates the signature.
    let request = InstallRequest {
        package_path: &path,
        extensions_dir: &extensions_dir,
        expected_sha256: Some(&sha),
        signature: Some(&signature),
        download_url: "https://evil.example.com/signed-ext.ns3ext",
        public_keys: &[public_key],
        min_trust: TrustTier::Signed,
        source: InstallSource::Local,
        registry_url: None,
        expected_name: None,
        expected_version: None,
        enabled: None,
    };
    assert!(install_package(request).is_err());

    // Trust helpers reject malformed keys/checksums.
    assert!(trust::parse_public_key("not-base64!!").is_err());
    assert!(trust::parse_public_key(&B64.encode([1u8; 31])).is_err());
    assert!(trust::normalize_sha256("xyz").is_err());
    assert!(TrustTier::parse("signed").is_ok());
    assert!(TrustTier::parse("bogus").is_err());

    let _ = fs::remove_dir_all(&dir);
}

fn valid_registry() -> Value {
    json!({
        "schemaVersion": 1,
        "extensions": [
            {
                "id": "pkg-ext",
                "displayName": "Package Test",
                "version": "1.1.0",
                "url": "https://example.com/packages/pkg-ext-1.1.0.ns3ext",
                "sha256": "a".repeat(64),
                "signature": B64.encode([1u8; 64])
            }
        ]
    })
}

#[test]
fn validates_and_compares_registry_indexes() {
    let index: RegistryIndex = serde_json::from_value(valid_registry()).unwrap();
    index.validate().unwrap();
    assert!(index.find("pkg-ext").is_some());
    assert!(index.find("missing").is_none());

    let mut bad = valid_registry();
    bad["schemaVersion"] = json!(2);
    assert!(registry::parse_registry(bad.to_string().as_bytes()).is_err());

    let mut bad = valid_registry();
    bad["extensions"][0]["url"] = json!("http://example.com/pkg.ns3ext");
    assert!(registry::parse_registry(bad.to_string().as_bytes()).is_err());

    let mut bad = valid_registry();
    bad["extensions"][0]["sha256"] = json!("not-a-sha");
    assert!(registry::parse_registry(bad.to_string().as_bytes()).is_err());

    let mut bad = valid_registry();
    bad["extensions"][0]["id"] = json!("Bad Id");
    assert!(registry::parse_registry(bad.to_string().as_bytes()).is_err());

    let mut bad = valid_registry();
    bad["extensions"][0]["signature"] = json!("not base64!");
    assert!(registry::parse_registry(bad.to_string().as_bytes()).is_err());

    let mut bad = valid_registry();
    let duplicate = bad["extensions"][0].clone();
    bad["extensions"].as_array_mut().unwrap().push(duplicate);
    assert!(registry::parse_registry(bad.to_string().as_bytes()).is_err());

    // Localhost http URLs are accepted for development.
    let mut local = valid_registry();
    local["extensions"][0]["url"] = json!("http://127.0.0.1:8080/pkg.ns3ext");
    registry::parse_registry(local.to_string().as_bytes()).unwrap();

    // Update detection.
    let installed = ns3_core::InstalledExtension {
        name: "pkg-ext".into(),
        display_name: "Package Test".into(),
        version: "1.0.0".into(),
        package_file: "packages/pkg-ext.ns3ext".into(),
        manifest: Default::default(),
        sha256: "b".repeat(64),
        trust: TrustTier::Checksum,
        enabled: true,
        source: InstallSource::Local,
        registry_url: None,
        download_url: None,
        signature: None,
        installed_at: String::new(),
    };
    let update = registry::available_update(&installed, &index).unwrap();
    assert_eq!(update.version, "1.1.0");

    let mut current = installed.clone();
    current.version = "1.1.0".into();
    assert!(registry::available_update(&current, &index).is_none());
    current.version = "2.0.0".into();
    assert!(registry::available_update(&current, &index).is_none());
}

/// Minimal one-request HTTP server used to exercise download + install paths.
fn serve_once(body: Vec<u8>) -> (String, std::thread::JoinHandle<()>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = listener.local_addr().unwrap();
    let handle = std::thread::spawn(move || {
        if let Ok((mut stream, _)) = listener.accept() {
            let mut request = [0u8; 2048];
            let _ = stream.read(&mut request);
            let header = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            let _ = stream.write_all(header.as_bytes());
            let _ = stream.write_all(&body);
            let _ = stream.flush();
        }
    });
    (format!("http://{address}"), handle)
}

#[test]
fn downloads_and_installs_registry_entries_from_localhost() {
    let dir = temp_dir("registry-install");
    let extensions_dir = dir.join("extensions");
    let bytes = build_zip(&manifest_value("reg-ext", "1.0.0"), &script_bytes());
    let sha = trust::sha256_hex(&bytes);
    let (base, server) = serve_once(bytes.clone());
    let url = format!("{base}/reg-ext.ns3ext");
    let entry = RegistryEntry {
        id: "reg-ext".into(),
        version: "1.0.0".into(),
        url: url.clone(),
        sha256: sha.clone(),
        ..Default::default()
    };
    entry.validate().unwrap();

    let outcome = registry::install_registry_entry(
        &extensions_dir,
        "http://127.0.0.1/registry.json",
        &entry,
        &[],
        TrustTier::Checksum,
    )
    .unwrap();
    server.join().unwrap();

    assert_eq!(outcome.extension.name, "reg-ext");
    assert_eq!(outcome.extension.source, InstallSource::Registry);
    assert_eq!(outcome.extension.trust, TrustTier::Checksum);
    assert_eq!(
        outcome.extension.registry_url.as_deref(),
        Some("http://127.0.0.1/registry.json")
    );
    assert_eq!(
        outcome.extension.download_url.as_deref(),
        Some(url.as_str())
    );
    assert!(outcome.extension.package_path(&extensions_dir).exists());

    // No leftover download temp files.
    let leftovers: Vec<_> = fs::read_dir(&extensions_dir)
        .unwrap()
        .filter_map(Result::ok)
        .filter(|entry| {
            entry
                .file_name()
                .to_string_lossy()
                .starts_with(".download-")
        })
        .collect();
    assert!(leftovers.is_empty());

    // Checksum mismatch fails before installation; no package gets written.
    let extensions_dir2 = dir.join("extensions2");
    let wrong_sha = "f".repeat(64);
    let (base2, server2) = serve_once(bytes.clone());
    let entry2 = RegistryEntry {
        id: "reg-ext".into(),
        version: "1.0.0".into(),
        url: format!("{base2}/reg-ext.ns3ext"),
        sha256: wrong_sha,
        ..Default::default()
    };
    let error = registry::install_registry_entry(
        &extensions_dir2,
        "http://127.0.0.1/registry.json",
        &entry2,
        &[],
        TrustTier::Checksum,
    )
    .unwrap_err()
    .to_string();
    server2.join().unwrap();
    assert!(error.contains("checksum mismatch"), "got: {error}");
    assert!(!extensions_dir2.join("packages/reg-ext.ns3ext").exists());

    // Version mismatch between registry entry and manifest fails.
    let extensions_dir3 = dir.join("extensions3");
    let (base3, server3) = serve_once(bytes.clone());
    let entry3 = RegistryEntry {
        id: "reg-ext".into(),
        version: "9.9.9".into(),
        url: format!("{base3}/reg-ext.ns3ext"),
        sha256: sha,
        ..Default::default()
    };
    let error = registry::install_registry_entry(
        &extensions_dir3,
        "http://127.0.0.1/registry.json",
        &entry3,
        &[],
        TrustTier::Unverified,
    )
    .unwrap_err()
    .to_string();
    server3.join().unwrap();
    assert!(error.contains("does not match expected"), "got: {error}");
    assert!(!extensions_dir3.join("packages/reg-ext.ns3ext").exists());

    let _ = fs::remove_dir_all(&dir);
}

/// Minimal two-request server: redirects the first request to [location], then
/// serves [body] on the next connection.
fn serve_redirect_and_body(location: &str, body: Vec<u8>) -> (String, std::thread::JoinHandle<()>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = listener.local_addr().unwrap();
    let location = location.to_string();
    let handle = std::thread::spawn(move || {
        if let Ok((mut stream, _)) = listener.accept() {
            let mut request = [0u8; 2048];
            let _ = stream.read(&mut request);
            let header = format!(
                "HTTP/1.1 302 Found\r\nLocation: {location}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            );
            let _ = stream.write_all(header.as_bytes());
            let _ = stream.flush();
        }
        if let Ok((mut stream, _)) = listener.accept() {
            let mut request = [0u8; 2048];
            let _ = stream.read(&mut request);
            let header = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            let _ = stream.write_all(header.as_bytes());
            let _ = stream.write_all(&body);
            let _ = stream.flush();
        }
    });
    (format!("http://{address}"), handle)
}

#[test]
fn registry_fetch_follows_redirects_and_enforces_size_limits() {
    let body = valid_registry().to_string().into_bytes();
    let (base, server) = serve_redirect_and_body("/registry.json", body);
    let fetched = registry::fetch_registry(&format!("{base}/start")).unwrap();
    server.join().unwrap();
    assert_eq!(fetched.extensions.len(), 1);
    assert_eq!(fetched.extensions[0].id, "pkg-ext");

    // Oversized indexes are rejected before parsing.
    let oversized = vec![b' '; MAX_REGISTRY_BYTES + 1];
    let error = registry::parse_registry(&oversized)
        .unwrap_err()
        .to_string();
    assert!(error.contains("too large"), "got: {error}");

    // The fetcher enforces the same cap on HTTP responses.
    let (base, server) = serve_once(oversized);
    let error = registry::fetch_registry(&format!("{base}/registry.json"))
        .unwrap_err()
        .to_string();
    server.join().unwrap();
    assert!(
        error.contains("too large") || error.contains("exceeds"),
        "got: {error}"
    );
}

#[test]
fn signed_registry_installs_verify_metadata_and_trust() {
    let dir = temp_dir("signed-registry");
    let bytes = build_zip(&manifest_value("signed-reg", "1.0.0"), &script_bytes());
    let sha = trust::sha256_hex(&bytes);
    let key = signing_key();
    let public_key = public_key_b64(&key);
    let wrong_key = public_key_b64(&SigningKey::from_bytes(&[9u8; 32]));

    // Valid signature over id|version|sha256|url installs as signed.
    let (base, server) = serve_once(bytes.clone());
    let url = format!("{base}/signed-reg.ns3ext");
    let signature = B64.encode(
        key.sign(trust::signing_payload("signed-reg", "1.0.0", &sha, &url).as_bytes())
            .to_bytes(),
    );
    let entry = RegistryEntry {
        id: "signed-reg".into(),
        version: "1.0.0".into(),
        url: url.clone(),
        sha256: sha.clone(),
        signature: Some(signature),
        ..Default::default()
    };
    entry.validate().unwrap();
    let extensions_dir = dir.join("extensions");
    let outcome = registry::install_registry_entry(
        &extensions_dir,
        "http://127.0.0.1/registry.json",
        &entry,
        &[public_key.clone()],
        TrustTier::Signed,
    )
    .unwrap();
    server.join().unwrap();
    assert_eq!(outcome.extension.name, "signed-reg");
    assert_eq!(outcome.extension.source, InstallSource::Registry);
    assert_eq!(outcome.extension.trust, TrustTier::Signed);

    // A signature bound to the download URL fails with a different key.
    let (base, server) = serve_once(bytes.clone());
    let url = format!("{base}/signed-reg.ns3ext");
    let signature = B64.encode(
        key.sign(trust::signing_payload("signed-reg", "1.0.0", &sha, &url).as_bytes())
            .to_bytes(),
    );
    let entry = RegistryEntry {
        id: "signed-reg".into(),
        version: "1.0.0".into(),
        url,
        sha256: sha.clone(),
        signature: Some(signature),
        ..Default::default()
    };
    let failed_extensions = dir.join("extensions-failed");
    let error = registry::install_registry_entry(
        &failed_extensions,
        "http://127.0.0.1/registry.json",
        &entry,
        &[wrong_key],
        TrustTier::Signed,
    )
    .unwrap_err()
    .to_string();
    server.join().unwrap();
    assert!(
        error.contains("signature verification failed"),
        "got: {error}"
    );
    assert!(
        !failed_extensions
            .join("packages/signed-reg.ns3ext")
            .exists()
    );

    // Unsigned entries are rejected when signed trust is required.
    let (base, server) = serve_once(bytes);
    let entry = RegistryEntry {
        id: "signed-reg".into(),
        version: "1.0.0".into(),
        url: format!("{base}/signed-reg.ns3ext"),
        sha256: sha,
        ..Default::default()
    };
    let rejected_extensions = dir.join("extensions-rejected");
    let error = registry::install_registry_entry(
        &rejected_extensions,
        "http://127.0.0.1/registry.json",
        &entry,
        &[public_key],
        TrustTier::Signed,
    )
    .unwrap_err()
    .to_string();
    server.join().unwrap();
    assert!(error.contains("below required minimum"), "got: {error}");
    assert!(
        !rejected_extensions
            .join("packages/signed-reg.ns3ext")
            .exists()
    );

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn registry_fetch_validates_url_and_parses_http_response() {
    let index = valid_registry().to_string();
    let (base, server) = serve_once(index.into_bytes());
    let fetched = registry::fetch_registry(&format!("{base}/registry.json")).unwrap();
    server.join().unwrap();
    assert_eq!(fetched.extensions.len(), 1);
    assert_eq!(fetched.extensions[0].id, "pkg-ext");

    // Non-localhost plain HTTP is rejected before any network access.
    let error = registry::fetch_registry("http://example.com/registry.json")
        .unwrap_err()
        .to_string();
    assert!(error.contains("https://"), "got: {error}");
}

#[test]
fn bundled_extensions_pass_manifest_validation() {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("app")
        .join("assets")
        .join("extensions");
    if !dir.exists() {
        return;
    }
    for name in [
        "ns3-stream",
        "ns3-amazon-music",
        "ns3-apple-music",
        "ns3-source",
    ] {
        let path = dir.join(format!("{name}.ns3ext"));
        let contents = package::inspect_package(&path)
            .unwrap_or_else(|error| panic!("{}: {error}", path.display()));
        assert_eq!(contents.manifest.name, name);
        contents
            .manifest
            .ensure_compatible(
                ns3_core::version::DEFAULT_APP_VERSION,
                ns3_core::SUPPORTED_RUNTIME_FEATURES,
            )
            .unwrap_or_else(|error| panic!("{name}: {error}"));
        if name == "ns3-amazon-music" {
            assert!(
                contents.manifest.secret_keys().contains("accessToken"),
                "Amazon Music accessToken must be declared secret"
            );
        }
        if name == "ns3-apple-music" {
            let secrets = contents.manifest.secret_keys();
            assert!(
                secrets.contains("appleMediaUserToken"),
                "Apple Music media-user-token must be declared secret"
            );
            assert!(
                secrets.contains("appleDeveloperToken"),
                "Apple Music developer token must be declared secret"
            );
        }
    }
}
