//! Extension registry index fetching, caching and installation.
//!
//! The registry is a small JSON document listing downloadable `.ns3ext`
//! packages with a checksum and optional Ed25519 signature. Fetching is
//! HTTPS-only (plain HTTP is accepted only for localhost development), bounded
//! by size limits, and every downloaded package is re-validated as a package
//! before it is installed.

use std::{
    collections::BTreeSet,
    fs,
    io::Read,
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
    time::Duration,
};

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::{
    env,
    error::{Ns3Error, Result},
    package::{
        self, InstallOutcome, InstallRequest, InstallSource, InstalledExtension, MAX_ARCHIVE_BYTES,
    },
    trust::{self, TrustTier},
    version::{parse_semver, validate_feature_syntax},
};

pub const REGISTRY_SCHEMA_VERSION: u32 = 1;
pub const MAX_REGISTRY_BYTES: usize = 2 * 1024 * 1024;
const REGISTRY_CACHE_FILE: &str = "registry.json";
const FETCH_TIMEOUT: Duration = Duration::from_secs(30);
const FETCH_REDIRECT_LIMIT: usize = 5;

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct RegistryIndex {
    #[serde(default)]
    pub schema_version: u32,
    #[serde(default)]
    pub extensions: Vec<RegistryEntry>,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct RegistryEntry {
    #[serde(alias = "name")]
    pub id: String,
    #[serde(default)]
    pub display_name: String,
    #[serde(default)]
    pub description: String,
    pub version: String,
    pub url: String,
    pub sha256: String,
    #[serde(default)]
    pub signature: Option<String>,
    #[serde(default)]
    pub min_app_version: Option<String>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RegistryCache {
    pub url: String,
    pub fetched_at: String,
    pub index: RegistryIndex,
}

impl RegistryIndex {
    pub fn validate(&self) -> Result<()> {
        if self.schema_version != REGISTRY_SCHEMA_VERSION {
            return Err(Ns3Error::new(format!(
                "unsupported registry schema version {} (expected {})",
                self.schema_version, REGISTRY_SCHEMA_VERSION
            )));
        }
        let mut seen = BTreeSet::new();
        for entry in &self.extensions {
            validate_entry(entry)?;
            if !seen.insert(entry.id.clone()) {
                return Err(Ns3Error::new(format!(
                    "duplicate registry entry `{}`",
                    entry.id
                )));
            }
        }
        Ok(())
    }

    pub fn find(&self, id: &str) -> Option<&RegistryEntry> {
        self.extensions.iter().find(|entry| entry.id == id)
    }
}

impl RegistryEntry {
    pub fn validate(&self) -> Result<()> {
        validate_entry(self)
    }

    /// Canonical string covered by the package signature.
    pub fn signing_payload(&self) -> String {
        trust::signing_payload(&self.id, &self.version, &self.sha256, &self.url)
    }
}

fn validate_entry(entry: &RegistryEntry) -> Result<()> {
    package::validate_extension_name(&entry.id)?;
    parse_semver("registry.version", &entry.version)
        .map_err(|error| Ns3Error::new(error.to_string()))?;
    if let Some(min_version) = &entry.min_app_version {
        parse_semver("registry.minAppVersion", min_version)
            .map_err(|error| Ns3Error::new(error.to_string()))?;
    }
    trust::normalize_sha256(&entry.sha256)?;
    validate_fetch_url(&entry.url)?;
    if let Some(signature) = &entry.signature {
        let trimmed = signature.trim();
        if !trimmed.is_empty() {
            use base64::{Engine as _, engine::general_purpose::STANDARD as B64};
            let decoded = B64
                .decode(trimmed)
                .map_err(|_| Ns3Error::new("registry signature is not valid base64"))?;
            if decoded.len() != 64 {
                return Err(Ns3Error::new("registry signature must decode to 64 bytes"));
            }
        }
    }
    // Keep syntax validation available for future registry feature
    // negotiation; unknown but syntactically valid features are allowed here
    // and rejected when the package manifest is checked at load.
    if let Some(features) = entry.extra.get("requiredRuntimeFeatures") {
        let list = features.as_array().ok_or_else(|| {
            Ns3Error::new("registry requiredRuntimeFeatures must be an array of strings")
        })?;
        for feature in list {
            let Some(text) = feature.as_str() else {
                return Err(Ns3Error::new(
                    "registry requiredRuntimeFeatures must be strings",
                ));
            };
            validate_feature_syntax(text).map_err(|error| Ns3Error::new(error.to_string()))?;
        }
    }
    Ok(())
}

/// Validate a URL that the host is about to fetch registry/package data from.
pub fn validate_fetch_url(value: &str) -> Result<reqwest::Url> {
    let url = reqwest::Url::parse(value)
        .map_err(|error| Ns3Error::new(format!("invalid URL `{value}`: {error}")))?;
    if !url.username().is_empty() || url.password().is_some() {
        return Err(Ns3Error::new(
            "URLs with embedded credentials are not allowed",
        ));
    }
    match url.scheme() {
        "https" => {}
        "http" if is_localhost(&url) => {}
        "http" => {
            return Err(Ns3Error::new(
                "registry and package URLs must use https:// (plain http is allowed only for localhost)",
            ));
        }
        scheme => {
            return Err(Ns3Error::new(format!(
                "unsupported URL scheme `{scheme}` for registry/package fetch"
            )));
        }
    }
    if url.host_str().is_none() {
        return Err(Ns3Error::new("URL is missing a host"));
    }
    Ok(url)
}

fn is_localhost(url: &reqwest::Url) -> bool {
    matches!(
        url.host_str(),
        Some("localhost") | Some("127.0.0.1") | Some("::1") | Some("[::1]")
    )
}

fn build_http_client() -> Result<reqwest::blocking::Client> {
    let tls = env::tls_client_config()?;
    let redirect_policy = reqwest::redirect::Policy::custom(|attempt| {
        if attempt.previous().len() >= FETCH_REDIRECT_LIMIT {
            return attempt.error("too many redirects");
        }
        let next = attempt.url();
        if !next.username().is_empty() || next.password().is_some() {
            return attempt.error("redirect with embedded credentials refused");
        }
        let scheme = next.scheme().to_string();
        let localhost = is_localhost(next);
        match scheme.as_str() {
            "https" => attempt.follow(),
            "http" if localhost => attempt.follow(),
            other => attempt.error(format!("redirect to unsupported URL scheme `{other}`")),
        }
    });
    let client = reqwest::blocking::Client::builder()
        .timeout(FETCH_TIMEOUT)
        .redirect(redirect_policy)
        .user_agent(concat!("ns3/", env!("CARGO_PKG_VERSION")))
        .tls_backend_preconfigured(tls)
        .build()?;
    Ok(client)
}

fn fetch_bytes(url: &str, max_bytes: usize) -> Result<Vec<u8>> {
    let parsed = validate_fetch_url(url)?;
    let client = build_http_client()?;
    let response = client
        .get(parsed)
        .send()
        .map_err(|error| Ns3Error::new(format!("fetch failed: {error}")))?;

    // Re-check the final URL after redirects.
    let final_url = response.url().clone();
    if final_url.scheme() != "https" && !(final_url.scheme() == "http" && is_localhost(&final_url))
    {
        return Err(Ns3Error::new(
            "fetch was redirected to a non-https URL; refusing download",
        ));
    }
    let status = response.status();
    if !status.is_success() {
        return Err(Ns3Error::new(format!(
            "fetch failed: HTTP {} from {final_url}",
            status.as_u16()
        )));
    }
    if let Some(length) = response.content_length() {
        if length > max_bytes as u64 {
            return Err(Ns3Error::new(format!(
                "response is too large ({length} bytes, limit {max_bytes})"
            )));
        }
    }
    let mut buffer = Vec::new();
    response
        .take(max_bytes as u64 + 1)
        .read_to_end(&mut buffer)?;
    if buffer.len() > max_bytes {
        return Err(Ns3Error::new(format!(
            "response exceeds the {max_bytes} byte limit"
        )));
    }
    Ok(buffer)
}

/// Fetch and parse a registry index. Does not write a cache.
pub fn fetch_registry(url: &str) -> Result<RegistryIndex> {
    let bytes = fetch_bytes(url, MAX_REGISTRY_BYTES)?;
    parse_registry(&bytes)
}

pub fn parse_registry(bytes: &[u8]) -> Result<RegistryIndex> {
    if bytes.len() > MAX_REGISTRY_BYTES {
        return Err(Ns3Error::new("registry index is too large"));
    }
    let index: RegistryIndex = serde_json::from_slice(bytes)
        .map_err(|error| Ns3Error::new(format!("invalid registry JSON: {error}")))?;
    index.validate()?;
    Ok(index)
}

/// Fetch a registry index and store it in `<extensionsDir>/registry.json`.
pub fn fetch_and_cache_registry(url: &str, extensions_dir: &Path) -> Result<RegistryCache> {
    let index = fetch_registry(url)?;
    let cache = RegistryCache {
        url: url.to_string(),
        fetched_at: chrono::Utc::now().to_rfc3339(),
        index,
    };
    cache_registry(extensions_dir, &cache)?;
    Ok(cache)
}

static REGISTRY_TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

pub fn cache_registry(extensions_dir: &Path, cache: &RegistryCache) -> Result<PathBuf> {
    fs::create_dir_all(extensions_dir)?;
    let path = extensions_dir.join(REGISTRY_CACHE_FILE);
    let text = serde_json::to_string_pretty(cache)?;
    let counter = REGISTRY_TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let temp = extensions_dir.join(format!(".registry.{}.{counter}.tmp", std::process::id()));
    if let Err(err) = fs::write(&temp, text) {
        let _ = fs::remove_file(&temp);
        return Err(err.into());
    }
    if let Err(err) = fs::rename(&temp, &path) {
        let _ = fs::remove_file(&temp);
        return Err(err.into());
    }
    Ok(path)
}

pub fn load_cached_registry(extensions_dir: &Path) -> Result<Option<RegistryCache>> {
    let path = extensions_dir.join(REGISTRY_CACHE_FILE);
    match fs::read_to_string(&path) {
        Ok(text) => {
            let cache: RegistryCache = serde_json::from_str(&text)
                .map_err(|error| Ns3Error::new(format!("invalid cached registry: {error}")))?;
            cache.index.validate()?;
            Ok(Some(cache))
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error.into()),
    }
}

/// Download and install one registry entry.
#[allow(clippy::too_many_arguments)]
pub fn install_registry_entry(
    extensions_dir: &Path,
    registry_url: &str,
    entry: &RegistryEntry,
    public_keys: &[String],
    min_trust: TrustTier,
) -> Result<InstallOutcome> {
    entry.validate()?;
    let bytes = fetch_bytes(&entry.url, MAX_ARCHIVE_BYTES as usize)?;

    // Fail before touching disk if the checksum does not match.
    let actual = trust::sha256_hex(&bytes);
    let expected = trust::normalize_sha256(&entry.sha256)?;
    if actual != expected {
        return Err(Ns3Error::new(format!(
            "package checksum mismatch (expected {expected}, got {actual})"
        )));
    }

    // Stage the downloaded bytes next to installed packages, then run the same
    // strict package inspection + trust verification as local installs.
    fs::create_dir_all(extensions_dir)?;
    let temp_name = format!(
        ".download-{}-{}-{}.ns3ext",
        entry.id,
        std::process::id(),
        chrono::Utc::now().timestamp_nanos_opt().unwrap_or(0)
    );
    let temp_path = extensions_dir.join(temp_name);
    fs::write(&temp_path, &bytes)?;
    let outcome = package::install_package(InstallRequest {
        package_path: &temp_path,
        extensions_dir,
        expected_sha256: Some(&entry.sha256),
        signature: entry.signature.as_deref(),
        download_url: &entry.url,
        public_keys,
        min_trust,
        source: InstallSource::Registry,
        registry_url: Some(registry_url.to_string()),
        expected_name: Some(&entry.id),
        expected_version: Some(&entry.version),
        enabled: None,
    });
    let _ = fs::remove_file(&temp_path);
    outcome
}

/// Convenience helper for checking updates of installed extensions.
pub fn available_update<'a>(
    installed: &InstalledExtension,
    index: &'a RegistryIndex,
) -> Option<&'a RegistryEntry> {
    let entry = index.find(&installed.name)?;
    match crate::version::compare_versions(&entry.version, &installed.version) {
        Ok(std::cmp::Ordering::Greater) => Some(entry),
        _ => None,
    }
}
