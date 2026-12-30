//! Extension package inspection, installation and installed-package registry.
//!
//! A `.ns3ext` package is a ZIP archive (or a plain directory during
//! development) containing exactly `manifest.json` and `index.js`. Archives
//! are treated as untrusted input: size limits, entry allow-list, duplicate
//! detection and compression-ratio checks all run before anything is written
//! into the extension directory.

use std::{
    collections::BTreeSet,
    fs,
    io::Read,
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
};

use serde::{Deserialize, Serialize};

use crate::{
    error::{Ns3Error, Result},
    manifest::Manifest,
    trust::{self, TrustTier, sha256_hex},
};

pub const MAX_ARCHIVE_BYTES: u64 = 25 * 1024 * 1024;
pub const MAX_MANIFEST_BYTES: usize = 1024 * 1024;
pub const MAX_SCRIPT_BYTES: usize = 10 * 1024 * 1024;
pub const MAX_TOTAL_UNCOMPRESSED_BYTES: u64 = 32 * 1024 * 1024;
pub const MAX_COMPRESSION_RATIO: u64 = 100;
pub const COMPRESSION_RATIO_MIN_SIZE: u64 = 64 * 1024;

const MANIFEST_ENTRY: &str = "manifest.json";
const SCRIPT_ENTRY: &str = "index.js";
const PACKAGES_SUBDIR: &str = "packages";
const INSTALLED_FILE: &str = "installed.json";
const INSTALLED_SCHEMA_VERSION: u32 = 1;

/// Public metadata returned by `inspect_package`.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PackageContents {
    pub manifest: Manifest,
    pub sha256: String,
    pub manifest_size: usize,
    pub script_size: usize,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum InstallSource {
    Bundled,
    Local,
    Registry,
}

impl Default for InstallSource {
    fn default() -> Self {
        Self::Local
    }
}

/// One installed extension record persisted in `installed.json`.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct InstalledExtension {
    pub name: String,
    #[serde(default)]
    pub display_name: String,
    pub version: String,
    /// Relative package path under the extensions directory.
    pub package_file: String,
    #[serde(default)]
    pub manifest: Manifest,
    pub sha256: String,
    pub trust: TrustTier,
    pub enabled: bool,
    pub source: InstallSource,
    #[serde(default)]
    pub registry_url: Option<String>,
    #[serde(default)]
    pub download_url: Option<String>,
    #[serde(default)]
    pub signature: Option<String>,
    pub installed_at: String,
}

impl InstalledExtension {
    pub fn package_path(&self, extensions_dir: &Path) -> PathBuf {
        extensions_dir.join(&self.package_file)
    }
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct InstalledFile {
    #[serde(default)]
    schema_version: u32,
    #[serde(default)]
    extensions: Vec<InstalledExtension>,
}

/// Persistent list of installed extensions (`extensions/installed.json`).
pub struct InstalledStore {
    extensions_dir: PathBuf,
    entries: Vec<InstalledExtension>,
}

impl InstalledStore {
    pub fn load(extensions_dir: &Path) -> Result<Self> {
        let path = extensions_dir.join(INSTALLED_FILE);
        let entries = match fs::read_to_string(&path) {
            Ok(text) => {
                let parsed: InstalledFile = serde_json::from_str(&text)
                    .map_err(|error| Ns3Error::new(format!("invalid installed.json: {error}")))?;
                if parsed.schema_version > INSTALLED_SCHEMA_VERSION {
                    return Err(Ns3Error::new(format!(
                        "installed.json schema version {} is newer than supported {}",
                        parsed.schema_version, INSTALLED_SCHEMA_VERSION
                    )));
                }
                parsed.extensions
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Vec::new(),
            Err(error) => return Err(error.into()),
        };
        Ok(Self {
            extensions_dir: extensions_dir.to_path_buf(),
            entries,
        })
    }

    pub fn entries(&self) -> &[InstalledExtension] {
        &self.entries
    }

    pub fn get(&self, name: &str) -> Option<&InstalledExtension> {
        self.entries.iter().find(|entry| entry.name == name)
    }

    pub fn upsert(&mut self, extension: InstalledExtension) -> Result<()> {
        if let Some(existing) = self
            .entries
            .iter_mut()
            .find(|entry| entry.name == extension.name)
        {
            *existing = extension;
        } else {
            self.entries.push(extension);
        }
        self.save()
    }

    pub fn remove(&mut self, name: &str) -> Result<Option<InstalledExtension>> {
        let position = self.entries.iter().position(|entry| entry.name == name);
        let removed = position.map(|index| self.entries.remove(index));
        if removed.is_some() {
            self.save()?;
        }
        Ok(removed)
    }

    pub fn set_enabled(&mut self, name: &str, enabled: bool) -> Result<InstalledExtension> {
        let Some(entry) = self.entries.iter_mut().find(|entry| entry.name == name) else {
            return Err(Ns3Error::new(format!(
                "extension `{name}` is not installed"
            )));
        };
        entry.enabled = enabled;
        let updated = entry.clone();
        self.save()?;
        Ok(updated)
    }

    fn save(&self) -> Result<()> {
        fs::create_dir_all(&self.extensions_dir)?;
        let file = InstalledFile {
            schema_version: INSTALLED_SCHEMA_VERSION,
            extensions: self.entries.clone(),
        };
        let text = serde_json::to_string_pretty(&file)?;
        atomic_write(&self.extensions_dir.join(INSTALLED_FILE), text.as_bytes())
    }
}

/// Why `install_package` was called, used for trust verification and records.
pub struct InstallRequest<'a> {
    pub package_path: &'a Path,
    pub extensions_dir: &'a Path,
    pub expected_sha256: Option<&'a str>,
    pub signature: Option<&'a str>,
    pub download_url: &'a str,
    pub public_keys: &'a [String],
    pub min_trust: TrustTier,
    pub source: InstallSource,
    pub registry_url: Option<String>,
    pub expected_name: Option<&'a str>,
    pub expected_version: Option<&'a str>,
    pub enabled: Option<bool>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InstallOutcome {
    pub extension: InstalledExtension,
    pub updated: bool,
    pub previous_version: Option<String>,
}

/// Inspect a package from disk (ZIP archive or development directory).
pub fn inspect_package(path: &Path) -> Result<PackageContents> {
    if path.is_dir() {
        let (contents, _, _) = read_directory(path)?;
        return Ok(contents);
    }
    let metadata =
        fs::metadata(path).map_err(|error| Ns3Error::new(format!("package not found: {error}")))?;
    if metadata.len() > MAX_ARCHIVE_BYTES {
        return Err(Ns3Error::new(format!(
            "package is too large ({} bytes, limit {})",
            metadata.len(),
            MAX_ARCHIVE_BYTES
        )));
    }
    let bytes = fs::read(path)?;
    let (contents, _, _) = inspect_zip_bytes(&bytes)?;
    Ok(contents)
}

/// Inspect a package from an in-memory ZIP archive.
pub fn inspect_package_bytes(bytes: &[u8]) -> Result<PackageContents> {
    let (contents, _, _) = inspect_zip_bytes(bytes)?;
    Ok(contents)
}

/// Inspect raw archive bytes and return parsed metadata plus raw manifest/script.
fn inspect_zip_bytes(bytes: &[u8]) -> Result<(PackageContents, Vec<u8>, Vec<u8>)> {
    if bytes.len() as u64 > MAX_ARCHIVE_BYTES {
        return Err(Ns3Error::new(format!(
            "package is too large ({} bytes, limit {})",
            bytes.len(),
            MAX_ARCHIVE_BYTES
        )));
    }
    let cursor = std::io::Cursor::new(bytes);
    let mut archive = zip::ZipArchive::new(cursor)
        .map_err(|error| Ns3Error::new(format!("invalid package archive: {error}")))?;

    let mut seen = BTreeSet::new();
    let mut manifest_raw: Option<Vec<u8>> = None;
    let mut script_raw: Option<Vec<u8>> = None;
    let mut total_uncompressed: u64 = 0;

    for index in 0..archive.len() {
        let mut entry = archive
            .by_index(index)
            .map_err(|error| Ns3Error::new(format!("invalid archive entry: {error}")))?;
        let raw_name = entry
            .name()
            .map_err(|error| Ns3Error::new(format!("invalid archive entry name: {error}")))?
            .into_owned();

        if raw_name.is_empty()
            || raw_name.starts_with('/')
            || raw_name.starts_with('\\')
            || raw_name.contains('\\')
            || raw_name
                .split('/')
                .any(|part| part.is_empty() || part == "." || part == "..")
        {
            return Err(Ns3Error::new(format!(
                "unsafe archive entry path `{raw_name}`"
            )));
        }
        if entry.encrypted() {
            return Err(Ns3Error::new(
                "encrypted extension packages are not supported",
            ));
        }
        if entry.is_dir() {
            return Err(Ns3Error::new(format!(
                "unexpected directory entry `{raw_name}` in package"
            )));
        }
        let allowed = match raw_name.as_str() {
            MANIFEST_ENTRY => Some((MAX_MANIFEST_BYTES, &mut manifest_raw)),
            SCRIPT_ENTRY => Some((MAX_SCRIPT_BYTES, &mut script_raw)),
            _ => None,
        };
        let Some((limit, slot)) = allowed else {
            return Err(Ns3Error::new(format!(
                "unexpected entry `{raw_name}` in package (only manifest.json and index.js are allowed)"
            )));
        };
        if !seen.insert(raw_name.clone()) {
            return Err(Ns3Error::new(format!(
                "duplicate archive entry `{raw_name}`"
            )));
        }

        let declared_size = entry.size();
        let compressed_size = entry.compressed_size();
        if declared_size > limit as u64 {
            return Err(Ns3Error::new(format!(
                "`{raw_name}` is too large (declared {declared_size} bytes, limit {limit})"
            )));
        }
        if declared_size >= COMPRESSION_RATIO_MIN_SIZE {
            if compressed_size == 0 || declared_size / compressed_size > MAX_COMPRESSION_RATIO {
                return Err(Ns3Error::new(format!(
                    "`{raw_name}` exceeds the maximum compression ratio"
                )));
            }
        }
        total_uncompressed = total_uncompressed.saturating_add(declared_size);
        if total_uncompressed > MAX_TOTAL_UNCOMPRESSED_BYTES {
            return Err(Ns3Error::new("package exceeds maximum uncompressed size"));
        }

        let mut buffer = Vec::new();
        entry
            .by_ref()
            .take(limit as u64 + 1)
            .read_to_end(&mut buffer)?;
        if buffer.len() > limit {
            return Err(Ns3Error::new(format!(
                "`{raw_name}` exceeds the {} byte limit",
                limit
            )));
        }
        *slot = Some(buffer);
    }

    let manifest_raw =
        manifest_raw.ok_or_else(|| Ns3Error::new("package is missing manifest.json"))?;
    let script_raw = script_raw.ok_or_else(|| Ns3Error::new("package is missing index.js"))?;
    let manifest_text = String::from_utf8(manifest_raw.clone())
        .map_err(|_| Ns3Error::new("manifest.json is not valid UTF-8"))?;
    if String::from_utf8(script_raw.clone()).is_err() {
        return Err(Ns3Error::new("index.js is not valid UTF-8"));
    }

    let manifest: Manifest = serde_json::from_str(&manifest_text)
        .map_err(|error| Ns3Error::new(format!("invalid manifest.json: {error}")))?;
    manifest
        .validate()
        .map_err(|error| Ns3Error::new(error.to_string()))?;

    let contents = PackageContents {
        manifest,
        sha256: sha256_hex(bytes),
        manifest_size: manifest_raw.len(),
        script_size: script_raw.len(),
    };
    Ok((contents, manifest_raw, script_raw))
}

fn read_directory(dir: &Path) -> Result<(PackageContents, Vec<u8>, Vec<u8>)> {
    let manifest_path = dir.join(MANIFEST_ENTRY);
    let script_path = dir.join(SCRIPT_ENTRY);
    let manifest_raw = read_limited(&manifest_path, MAX_MANIFEST_BYTES)?;
    let script_raw = read_limited(&script_path, MAX_SCRIPT_BYTES)?;
    let manifest_text = String::from_utf8(manifest_raw.clone())
        .map_err(|_| Ns3Error::new("manifest.json is not valid UTF-8"))?;
    if String::from_utf8(script_raw.clone()).is_err() {
        return Err(Ns3Error::new("index.js is not valid UTF-8"));
    }
    let manifest: Manifest = serde_json::from_str(&manifest_text)
        .map_err(|error| Ns3Error::new(format!("invalid manifest.json: {error}")))?;
    manifest
        .validate()
        .map_err(|error| Ns3Error::new(error.to_string()))?;

    let mut hasher_bytes = Vec::with_capacity(manifest_raw.len() + script_raw.len() + 1);
    hasher_bytes.extend_from_slice(&manifest_raw);
    hasher_bytes.push(0);
    hasher_bytes.extend_from_slice(&script_raw);

    let contents = PackageContents {
        manifest,
        sha256: sha256_hex(&hasher_bytes),
        manifest_size: manifest_raw.len(),
        script_size: script_raw.len(),
    };
    Ok((contents, manifest_raw, script_raw))
}

fn read_limited(path: &Path, limit: usize) -> Result<Vec<u8>> {
    let metadata = fs::metadata(path)
        .map_err(|error| Ns3Error::new(format!("cannot read {}: {error}", path.display())))?;
    if metadata.len() > limit as u64 {
        return Err(Ns3Error::new(format!(
            "{} is too large ({} bytes, limit {limit})",
            path.display(),
            metadata.len()
        )));
    }
    Ok(fs::read(path)?)
}

/// Install (or update) an extension package after trust verification.
pub fn install_package(request: InstallRequest<'_>) -> Result<InstallOutcome> {
    if request.package_path.is_dir() {
        return Err(Ns3Error::new(
            "only .ns3ext ZIP packages can be installed (directory packages are for development)",
        ));
    }
    let metadata = fs::metadata(request.package_path)
        .map_err(|error| Ns3Error::new(format!("package not found: {error}")))?;
    if metadata.len() > MAX_ARCHIVE_BYTES {
        return Err(Ns3Error::new(format!(
            "package is too large ({} bytes, limit {})",
            metadata.len(),
            MAX_ARCHIVE_BYTES
        )));
    }
    let bytes = fs::read(request.package_path)?;
    let (contents, _, _) = inspect_zip_bytes(&bytes)?;
    let manifest = &contents.manifest;

    if let Some(expected_name) = request.expected_name {
        if expected_name != manifest.name {
            return Err(Ns3Error::new(format!(
                "package name `{}` does not match expected `{expected_name}`",
                manifest.name
            )));
        }
    }
    if let Some(expected_version) = request.expected_version {
        if expected_version != manifest.version {
            return Err(Ns3Error::new(format!(
                "package version `{}` does not match expected `{expected_version}`",
                manifest.version
            )));
        }
    }

    let payload = trust::signing_payload(
        &manifest.name,
        &manifest.version,
        &contents.sha256,
        request.download_url,
    );
    let tier = trust::verify_trust(
        &payload,
        &contents.sha256,
        request.expected_sha256,
        request.signature,
        request.public_keys,
        request.min_trust,
    )?;

    let packages_dir = request.extensions_dir.join(PACKAGES_SUBDIR);
    fs::create_dir_all(&packages_dir)?;
    let relative_file = format!("{PACKAGES_SUBDIR}/{}.ns3ext", manifest.name);
    let target = request.extensions_dir.join(&relative_file);
    let temp = packages_dir.join(format!(".{}.{}.tmp", manifest.name, std::process::id()));
    fs::write(&temp, &bytes)?;
    if let Err(error) = fs::rename(&temp, &target) {
        let _ = fs::remove_file(&temp);
        return Err(error.into());
    }

    let mut store = InstalledStore::load(request.extensions_dir)?;
    let previous = store.get(&manifest.name).cloned();
    let enabled = request
        .enabled
        .or_else(|| previous.as_ref().map(|entry| entry.enabled))
        .unwrap_or(true);
    let record = InstalledExtension {
        name: manifest.name.clone(),
        display_name: manifest.display_name.clone(),
        version: manifest.version.clone(),
        package_file: relative_file,
        manifest: manifest.clone(),
        sha256: contents.sha256,
        trust: tier,
        enabled,
        source: request.source,
        registry_url: request.registry_url,
        download_url: (!request.download_url.is_empty()).then(|| request.download_url.to_string()),
        signature: request
            .signature
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(str::to_string),
        installed_at: chrono::Utc::now().to_rfc3339(),
    };
    store.upsert(record.clone())?;

    Ok(InstallOutcome {
        extension: record,
        updated: previous.is_some(),
        previous_version: previous.map(|entry| entry.version),
    })
}

pub fn uninstall_package(extensions_dir: &Path, name: &str) -> Result<Option<InstalledExtension>> {
    let mut store = InstalledStore::load(extensions_dir)?;
    let removed = store.remove(name)?;
    if let Some(entry) = &removed {
        let package = entry.package_path(extensions_dir);
        match fs::remove_file(&package) {
            Ok(()) => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => return Err(error.into()),
        }
        // Remove the empty package directory if this was the last package.
        let _ = fs::remove_dir(extensions_dir.join(PACKAGES_SUBDIR));
    }
    Ok(removed)
}

pub fn set_extension_enabled(
    extensions_dir: &Path,
    name: &str,
    enabled: bool,
) -> Result<InstalledExtension> {
    let mut store = InstalledStore::load(extensions_dir)?;
    store.set_enabled(name, enabled)
}

/// Check manifest name syntax without depending on a full manifest.
pub fn validate_extension_name(name: &str) -> Result<()> {
    if name.is_empty() || name.len() > 128 {
        return Err(Ns3Error::new("invalid extension name length"));
    }
    let mut chars = name.chars();
    let first = chars.next().unwrap_or('\0');
    if !(first.is_ascii_lowercase() || first.is_ascii_digit()) {
        return Err(Ns3Error::new(
            "extension name must start with a lowercase letter or digit",
        ));
    }
    if !chars.all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, '.' | '_' | '-'))
    {
        return Err(Ns3Error::new(
            "extension name may only contain lowercase letters, digits, '.', '_' and '-'",
        ));
    }
    Ok(())
}

static PACKAGE_TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

fn atomic_write(path: &Path, bytes: &[u8]) -> Result<()> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    let counter = PACKAGE_TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let temp = path.with_extension(format!(
        "{}.{}.{}.tmp",
        path.extension()
            .and_then(|value| value.to_str())
            .unwrap_or("json"),
        std::process::id(),
        counter
    ));
    if let Err(err) = fs::write(&temp, bytes) {
        let _ = fs::remove_file(&temp);
        return Err(err.into());
    }
    if let Err(err) = fs::rename(&temp, path) {
        let _ = fs::remove_file(&temp);
        return Err(err.into());
    }
    Ok(())
}
