use std::{
    cmp::Ordering,
    fs,
    path::PathBuf,
    sync::atomic::{AtomicU64, Ordering as AtomicOrdering},
};

use ns3_core::{
    Manifest, SUPPORTED_RUNTIME_FEATURES, SettingsStore, compare_versions, split_feature,
    validate_feature_syntax,
};
use serde_json::{Map, Value, json};

fn temp_dir(name: &str) -> PathBuf {
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let unique = COUNTER.fetch_add(1, AtomicOrdering::Relaxed);
    let dir = std::env::temp_dir().join(format!(
        "ns3-manifest-{name}-{}-{unique}",
        std::process::id()
    ));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    dir
}

fn sample_manifest() -> Value {
    json!({
        "name": "sample-ext",
        "displayName": "Sample Extension",
        "version": "1.2.3",
        "description": "manifest test",
        "author": "tester",
        "permissions": {
            "network": ["api.example.com", "*.cdn.example.com"],
            "storage": true,
            "file": false
        },
        "type": ["metadata_provider", "lyrics_provider"],
        "minAppVersion": "1.0.0",
        "requiredRuntimeFeatures": ["http@1", "storage@1"],
        "skipMetadataEnrichment": true,
        "skipBuiltInFallback": false,
        "searchBehavior": {
            "enabled": true,
            "placeholder": "Search...",
            "primary": true,
            "thumbnailRatio": "square"
        },
        "urlHandler": {
            "enabled": true,
            "patterns": ["music.example.com", "example.com/track"]
        },
        "qualityOptions": [
            { "id": "BEST", "label": "Best Available", "kind": "audio" },
            { "id": "LOW", "label": "Low", "description": "small stream" }
        ],
        "settings": [
            { "key": "apiBase", "label": "API Base", "type": "string", "default": "https://api.example.com", "required": true },
            { "key": "apiKey", "label": "API Key", "type": "string", "secret": true },
            { "key": "quality", "label": "Quality", "type": "select", "options": ["BEST", "LOW"], "default": "BEST" },
            { "key": "debug", "label": "Debug", "type": "boolean", "default": false },
            { "key": "clear_cache", "label": "Clear Cache", "type": "button", "action": "clearCache" }
        ],
        "serviceHealth": { "endpoint": "/health" }
    })
}

#[test]
fn parses_and_validates_typed_manifest_fields() {
    let manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.validate().unwrap();

    assert_eq!(manifest.name, "sample-ext");
    assert_eq!(manifest.version, "1.2.3");
    assert_eq!(manifest.types, vec!["metadata_provider", "lyrics_provider"]);
    assert_eq!(manifest.min_app_version.as_deref(), Some("1.0.0"));
    assert_eq!(
        manifest.required_runtime_features,
        vec!["http@1", "storage@1"]
    );
    assert!(manifest.skip_metadata_enrichment);
    assert!(!manifest.skip_builtin_fallback);

    let search = manifest.search_behavior.as_ref().unwrap();
    assert!(search.enabled);
    assert!(search.primary);
    assert_eq!(search.placeholder, "Search...");
    assert_eq!(search.thumbnail_ratio.as_deref(), Some("square"));

    let handler = manifest.url_handler.as_ref().unwrap();
    assert!(handler.enabled);
    assert_eq!(handler.patterns.len(), 2);

    assert_eq!(manifest.quality_options.len(), 2);
    assert_eq!(manifest.quality_options[0].kind.as_deref(), Some("audio"));

    let quality = manifest.setting("quality").unwrap();
    assert_eq!(quality.kind, "select");
    assert_eq!(quality.options.len(), 2);

    // Unknown fields survive serialization.
    assert_eq!(
        manifest.extra.get("serviceHealth"),
        Some(&json!({ "endpoint": "/health" }))
    );
    let round_trip: Manifest =
        serde_json::from_str(&serde_json::to_string(&manifest).unwrap()).unwrap();
    assert_eq!(round_trip, manifest);

    // Defaults exposed to initialize() include non-button settings only.
    let defaults = manifest.settings_config();
    assert_eq!(defaults["apiBase"], "https://api.example.com");
    assert_eq!(defaults["quality"], "BEST");
    assert_eq!(defaults["debug"], false);
    assert!(defaults.get("clear_cache").is_none());

    // Secrets set.
    let secrets = manifest.secret_keys();
    assert!(secrets.contains("apiKey"));
    assert!(!secrets.contains("apiBase"));

    // Version and feature compatibility pass.
    manifest
        .ensure_compatible("1.0.0", SUPPORTED_RUNTIME_FEATURES)
        .unwrap();
}

#[test]
fn rejects_invalid_structural_fields() {
    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.name = "Bad Name".to_string();
    assert!(manifest.validate().is_err());

    manifest.name = "Uppercase".to_string();
    assert!(manifest.validate().is_err());

    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.version = "not-semver".to_string();
    assert!(manifest.validate().is_err());

    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.min_app_version = Some("v-next".to_string());
    assert!(manifest.validate().is_err());

    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.types.clear();
    assert!(manifest.validate().is_err());

    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.types = vec!["metadata_provider".into(), "metadata_provider".into()];
    assert!(manifest.validate().is_err());

    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.types = vec!["unknown_provider".into()];
    assert!(manifest.validate().is_err());

    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.permissions.network = vec!["*".into()];
    assert!(manifest.validate().is_err());

    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.permissions.network = vec!["https://example.com/path".into()];
    assert!(manifest.validate().is_err());

    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.url_handler = Some(Default::default());
    manifest.url_handler.as_mut().unwrap().enabled = true;
    assert!(manifest.validate().is_err());

    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest
        .quality_options
        .push(manifest.quality_options[0].clone());
    assert!(manifest.validate().is_err());

    // Duplicate setting keys.
    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    let duplicate = manifest.settings[0].clone();
    manifest.settings.push(duplicate);
    assert!(manifest.validate().is_err());

    // Unknown setting type.
    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.settings[0].kind = "color".to_string();
    assert!(manifest.validate().is_err());

    // Select without options.
    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.settings[2].options.clear();
    assert!(manifest.validate().is_err());

    // Button without action.
    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.settings[4].action = None;
    assert!(manifest.validate().is_err());

    // Default with wrong type.
    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.settings[2].default = Some(json!("ULTRA"));
    assert!(manifest.validate().is_err());
}

#[test]
fn checks_app_version_and_runtime_features() {
    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.min_app_version = Some("2.0.0".into());
    manifest.validate().unwrap();
    let error = manifest
        .ensure_compatible("1.9.9", SUPPORTED_RUNTIME_FEATURES)
        .unwrap_err();
    assert_eq!(error.code(), "app_version_too_old");

    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.min_app_version = Some("5.6.0".into());
    manifest.required_runtime_features = vec!["signedSession@3".into()];
    // Structurally valid: package can be installed.
    manifest.validate().unwrap();
    // Unsupported feature is reported before the app-version mismatch.
    let error = manifest
        .ensure_compatible("1.0.0", SUPPORTED_RUNTIME_FEATURES)
        .unwrap_err();
    assert_eq!(error.code(), "unsupported_feature");
    assert!(error.to_string().contains("signedSession@3"));

    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.required_runtime_features = vec!["signedSession".into()];
    assert!(manifest.validate().is_err());

    let mut manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();
    manifest.required_runtime_features = vec!["http@1".into(), "http@1".into()];
    assert!(manifest.validate().is_err());
}

#[test]
fn version_helpers_compare_and_parse() {
    assert_eq!(compare_versions("1.0.0", "1.0.0").unwrap(), Ordering::Equal);
    assert_eq!(
        compare_versions("1.10.0", "1.9.9").unwrap(),
        Ordering::Greater
    );
    assert_eq!(
        compare_versions("v1.2.0", "1.1.9").unwrap(),
        Ordering::Greater
    );
    assert_eq!(compare_versions("1.2.3", "1.10.0").unwrap(), Ordering::Less);
    assert!(compare_versions("1.2", "1.2.0").is_err());

    assert_eq!(split_feature("http@1"), Some(("http", "1")));
    assert_eq!(
        split_feature("signedSession@3"),
        Some(("signedSession", "3"))
    );
    assert!(split_feature("http").is_none());
    assert!(split_feature("@1").is_none());
    assert!(split_feature("http@").is_none());
    assert!(split_feature("signed session@3").is_none());
    assert!(validate_feature_syntax("http@1").is_ok());
    assert!(validate_feature_syntax("http@v1").is_err());
}

#[test]
fn wildcard_domains_match_strictly() {
    let manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();

    assert!(manifest.allows_domain("api.example.com"));
    assert!(manifest.allows_domain("API.EXAMPLE.COM"));
    assert!(manifest.allows_domain("cdn.example.com"));
    assert!(manifest.allows_domain("a.b.cdn.example.com"));

    assert!(!manifest.allows_domain("evil-example.com"));
    assert!(!manifest.allows_domain("notexample.com"));
    assert!(!manifest.allows_domain("example.com.evil.com"));
    assert!(!manifest.allows_domain(""));
    assert!(!manifest.allows_domain("cdn.example.com.attacker.net"));
}

#[test]
fn settings_validate_redact_and_migrate_secrets() {
    let dir = temp_dir("settings");
    let mut raw = sample_manifest();
    raw["settings"][1]["default"] = json!("initial-secret");
    let manifest: Manifest = serde_json::from_value(raw).unwrap();
    manifest.validate().unwrap();

    let mut overrides = Map::new();
    overrides.insert("apiBase".into(), json!("https://custom.example.com"));
    overrides.insert("quality".into(), json!("LOW"));
    overrides.insert("apiKey".into(), json!("super-secret-token"));
    overrides.insert("debug".into(), json!(true));

    let mut store = SettingsStore::load(&manifest, &dir).unwrap();
    // Defaults are present, including the default secret.
    assert!(store.secrets_set().contains(&"apiKey".to_string()));
    store.update(&overrides).unwrap();

    let public = store.public_value();
    assert_eq!(public["apiBase"], "https://custom.example.com");
    assert_eq!(public["quality"], "LOW");
    assert_eq!(public["debug"], true);
    assert!(public.get("apiKey").is_none());

    let effective = store.effective_value();
    assert_eq!(effective["apiKey"], "super-secret-token");

    let payload = store.public_payload();
    assert!(payload["settings"].get("apiKey").is_none());
    assert_eq!(payload["secretsSet"], json!(["apiKey"]));
    assert_eq!(payload["missingRequired"], json!([]));

    let settings_text = fs::read_to_string(dir.join("settings.json")).unwrap();
    assert!(!settings_text.contains("super-secret-token"));
    assert!(!settings_text.contains("initial-secret"));
    let secrets_text = fs::read_to_string(dir.join("secrets.json")).unwrap();
    assert!(secrets_text.contains("super-secret-token"));

    // Reload preserves both public and secret values.
    let reloaded = SettingsStore::load(&manifest, &dir).unwrap();
    assert_eq!(
        reloaded.public_value()["apiBase"],
        "https://custom.example.com"
    );
    assert_eq!(reloaded.effective_value()["apiKey"], "super-secret-token");

    // Validation errors reject unknown, wrong-type and invalid-option values.
    let mut bad = Map::new();
    bad.insert("unknownKey".into(), json!("x"));
    assert!(store.update(&bad).is_err());

    let mut bad = Map::new();
    bad.insert("debug".into(), json!("yes"));
    assert!(store.update(&bad).is_err());

    let mut bad = Map::new();
    bad.insert("quality".into(), json!("ULTRA"));
    assert!(store.update(&bad).is_err());

    let mut bad = Map::new();
    bad.insert("clear_cache".into(), json!(true));
    assert!(store.update(&bad).is_err());

    // Clearing a secret hides it from secretsSet and clearing a required
    // setting surfaces the key (never a value) in missingRequired.
    let mut clear = Map::new();
    clear.insert("apiKey".into(), json!(""));
    store.update(&clear).unwrap();
    let payload = store.public_payload();
    assert_eq!(payload["secretsSet"], json!([]));
    assert!(payload["settings"].get("apiKey").is_none());

    let mut clear = Map::new();
    clear.insert("apiBase".into(), json!(""));
    store.update(&clear).unwrap();
    let payload = store.public_payload();
    assert_eq!(payload["missingRequired"], json!(["apiBase"]));
    assert_eq!(payload["settings"]["apiBase"], json!(""));

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn settings_migrate_legacy_plaintext_secret_file() {
    let dir = temp_dir("migrate");
    let manifest: Manifest = serde_json::from_value(sample_manifest()).unwrap();

    fs::write(
        dir.join("settings.json"),
        json!({ "apiBase": "https://legacy.example.com", "apiKey": "legacy-secret" }).to_string(),
    )
    .unwrap();

    let store = SettingsStore::load(&manifest, &dir).unwrap();
    assert!(store.public_value().get("apiKey").is_none());
    assert_eq!(store.effective_value()["apiKey"], "legacy-secret");
    assert_eq!(
        store.effective_value()["apiBase"],
        "https://legacy.example.com"
    );

    // Migration rewrote settings.json without the secret.
    let settings_text = fs::read_to_string(dir.join("settings.json")).unwrap();
    assert!(!settings_text.contains("legacy-secret"));
    let secrets_text = fs::read_to_string(dir.join("secrets.json")).unwrap();
    assert!(secrets_text.contains("legacy-secret"));

    let _ = fs::remove_dir_all(&dir);
}
