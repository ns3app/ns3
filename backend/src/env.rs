use std::{
    fs,
    path::{Component, Path, PathBuf},
    sync::{
        Arc, Mutex, MutexGuard, RwLock,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};

use reqwest::cookie::{CookieStore, Jar};
use serde_json::{Map, Value};

use crate::{
    error::{Ns3Error, Result},
    manifest::Manifest,
    settings::SettingsStore,
};

/// Cookie store wrapper so `http.clearCookies()` can drop all cookies at runtime.
pub struct ClearableCookieJar {
    inner: RwLock<Arc<Jar>>,
}

impl ClearableCookieJar {
    pub fn new() -> Self {
        Self {
            inner: RwLock::new(Arc::new(Jar::default())),
        }
    }

    pub fn clear(&self) {
        if let Ok(mut guard) = self.inner.write() {
            *guard = Arc::new(Jar::default());
        }
    }
}

impl CookieStore for ClearableCookieJar {
    fn set_cookies(
        &self,
        cookie_headers: &mut dyn Iterator<Item = &reqwest::header::HeaderValue>,
        url: &reqwest::Url,
    ) {
        if let Ok(guard) = self.inner.read() {
            guard.set_cookies(cookie_headers, url);
        }
    }

    fn cookies(&self, url: &reqwest::Url) -> Option<reqwest::header::HeaderValue> {
        self.inner.read().ok().and_then(|guard| guard.cookies(url))
    }
}

/// Shared state for one loaded extension instance.
pub struct Env {
    pub data_dir: PathBuf,
    /// Canonical root of `data_dir`, used to reject symlink escapes.
    pub canonical_data_dir: PathBuf,
    pub manifest: Manifest,
    pub client: reqwest::blocking::Client,
    proxied_client: Mutex<Option<(String, reqwest::blocking::Client)>>,
    pub cookies: Arc<ClearableCookieJar>,
    pub storage: Mutex<Map<String, Value>>,
    pub credentials: Mutex<Map<String, Value>>,
    pub auth: Mutex<Map<String, Value>>,
    pub pkce: Mutex<Map<String, Value>>,
    pub settings: Mutex<SettingsStore>,
}

impl Env {
    pub fn new(data_dir: PathBuf, manifest: Manifest) -> Result<Self> {
        let data_dir = normalize_path(&data_dir);
        fs::create_dir_all(&data_dir)?;
        let canonical_data_dir = fs::canonicalize(&data_dir)?;
        let tls = tls_client_config()?;

        let cookies = Arc::new(ClearableCookieJar::new());
        let redirect_permissions = manifest.permissions.clone();
        let redirect_policy = extension_redirect_policy(redirect_permissions);
        let client = reqwest::blocking::Client::builder()
            .cookie_provider(cookies.clone())
            .timeout(Duration::from_secs(30))
            .redirect(redirect_policy)
            .tls_backend_preconfigured(tls)
            .build()?;

        let storage = load_map(&data_dir.join("storage.json"));
        let credentials = load_map(&data_dir.join("credentials.json"));
        let auth = load_map(&data_dir.join("auth.json"));
        let settings = SettingsStore::load(&manifest, &data_dir)?;

        Ok(Self {
            data_dir,
            canonical_data_dir,
            manifest,
            client,
            proxied_client: Mutex::new(None),
            cookies,
            storage: Mutex::new(storage),
            credentials: Mutex::new(credentials),
            auth: Mutex::new(auth),
            pkce: Mutex::new(Map::new()),
            settings: Mutex::new(settings),
        })
    }

    /// Effective settings including secrets (used by `initialize()`).
    pub fn settings_value(&self) -> Value {
        lock(&self.settings).effective_value()
    }

    /// Public settings without secret values (safe to expose to the UI).
    pub fn public_settings(&self) -> Value {
        lock(&self.settings).public_value()
    }

    /// Merge validated overrides into the settings and persist them.
    pub fn update_settings(&self, overrides: &Map<String, Value>) -> Result<Value> {
        let mut store = lock(&self.settings);
        store.update(overrides)?;
        Ok(store.effective_value())
    }

    pub fn debug_enabled(&self) -> bool {
        lock(&self.settings).debug_enabled()
    }

    /// Return a cached HTTP client routed through `proxy_url` with the same
    /// cookie jar, redirect allowlist, and strict TLS verification as `client`.
    pub fn proxied_client(&self, proxy_url: &str) -> Result<reqwest::blocking::Client> {
        let mut slot = lock(&self.proxied_client);
        if let Some((cached_url, client)) = slot.as_ref() {
            if cached_url == proxy_url {
                return Ok(client.clone());
            }
        }
        let proxy = reqwest::Proxy::all(proxy_url)
            .map_err(|error| Ns3Error::new(format!("invalid proxy URL: {error}")))?;
        let tls = tls_client_config()?;
        let redirect_policy = extension_redirect_policy(self.manifest.permissions.clone());
        let client = reqwest::blocking::Client::builder()
            .proxy(proxy)
            .cookie_provider(self.cookies.clone())
            .connect_timeout(Duration::from_secs(6))
            .timeout(Duration::from_secs(15))
            .redirect(redirect_policy)
            .tls_backend_preconfigured(tls)
            .build()?;
        *slot = Some((proxy_url.to_string(), client.clone()));
        Ok(client)
    }

    pub fn save_storage(&self) -> Result<()> {
        save_map(&self.data_dir.join("storage.json"), &lock(&self.storage))
    }

    pub fn save_credentials(&self) -> Result<()> {
        save_map(
            &self.data_dir.join("credentials.json"),
            &lock(&self.credentials),
        )
    }

    pub fn save_auth(&self) -> Result<()> {
        save_map(&self.data_dir.join("auth.json"), &lock(&self.auth))
    }

    /// Resolve a path inside the extension sandbox.
    ///
    /// Relative paths are joined to the extension data directory. Traversal
    /// outside of it is rejected both lexically and after resolving symlinks
    /// in the deepest existing ancestor.
    pub fn resolve_path(&self, path: &str) -> Result<PathBuf> {
        let raw = Path::new(path);
        let candidate = if raw.is_absolute() {
            raw.to_path_buf()
        } else {
            self.data_dir.join(raw)
        };

        let normalized = normalize_path(&candidate);
        if !normalized.starts_with(&self.data_dir) {
            return Err(Ns3Error::new("file access denied: path is outside sandbox"));
        }

        // Find the deepest existing component (or file itself) and canonicalize
        // it. Any symlink pointing outside the sandbox is rejected here.
        let mut probe = normalized.clone();
        let mut suffix: Vec<std::ffi::OsString> = Vec::new();
        loop {
            match fs::symlink_metadata(&probe) {
                Ok(_) => break,
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                    let Some(name) = probe.file_name().map(|name| name.to_os_string()) else {
                        return Err(Ns3Error::new("file access denied: path is outside sandbox"));
                    };
                    suffix.push(name);
                    if !probe.pop() {
                        return Err(Ns3Error::new("file access denied: path is outside sandbox"));
                    }
                }
                Err(error) => return Err(error.into()),
            }
        }

        let canonical_existing = fs::canonicalize(&probe)
            .map_err(|_| Ns3Error::new("file access denied: path resolves outside sandbox"))?;
        if !canonical_existing.starts_with(&self.canonical_data_dir) {
            return Err(Ns3Error::new(
                "file access denied: path resolves outside sandbox",
            ));
        }

        let mut resolved = canonical_existing;
        for component in suffix.into_iter().rev() {
            resolved.push(component);
        }
        Ok(resolved)
    }
}

const MAX_REDIRECTS: usize = 10;

/// Redirect policy that re-checks every hop against the manifest network
/// allowlist and scheme rules (rather than only validating the initial URL).
fn extension_redirect_policy(
    permissions: crate::manifest::Permissions,
) -> reqwest::redirect::Policy {
    reqwest::redirect::Policy::custom(move |attempt| {
        if attempt.previous().len() >= MAX_REDIRECTS {
            return attempt.error("too many redirects");
        }
        let scheme = attempt.url().scheme().to_string();
        if !matches!(scheme.as_str(), "http" | "https") {
            return attempt.error(format!("redirect to unsupported URL scheme `{scheme}`"));
        }
        if scheme == "http" && attempt.previous().iter().any(|u| u.scheme() == "https") {
            return attempt.error("redirect downgrade from https to http refused");
        }
        let host = attempt.url().host_str().unwrap_or("").to_lowercase();
        if !permissions.allows_domain(&host) {
            return attempt.error(format!(
                "redirect to disallowed domain `{host}` (network access denied)"
            ));
        }
        attempt.follow()
    })
}

/// TLS configuration shared by extension HTTP and registry/package fetching.
pub(crate) fn tls_client_config() -> Result<rustls::ClientConfig> {
    // Use the bundled Mozilla root store instead of the platform verifier:
    // on Android the platform verifier needs JNI setup this app does not do.
    let mut roots = rustls::RootCertStore::empty();
    roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    let provider = std::sync::Arc::new(rustls::crypto::aws_lc_rs::default_provider());
    let config = rustls::ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .map_err(|error| Ns3Error::new(format!("tls config failed: {error}")))?
        .with_root_certificates(roots)
        .with_no_client_auth();
    Ok(config)
}

fn normalize_path(path: &Path) -> PathBuf {
    let mut normalized = PathBuf::new();
    for component in path.components() {
        match component {
            Component::ParentDir => {
                normalized.pop();
            }
            Component::CurDir => {}
            other => normalized.push(other.as_os_str()),
        }
    }
    normalized
}

pub fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn load_map(path: &Path) -> Map<String, Value> {
    match fs::read_to_string(path) {
        Ok(text) => serde_json::from_str(&text).unwrap_or_default(),
        Err(_) => Map::new(),
    }
}

static ATOMIC_TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

fn atomic_write(path: &Path, content: &str) -> Result<()> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    let counter = ATOMIC_TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let tmp = path.with_extension(format!(
        "{}.{}.{}.tmp",
        path.extension().and_then(|e| e.to_str()).unwrap_or("json"),
        std::process::id(),
        counter
    ));
    if let Err(err) = fs::write(&tmp, content) {
        let _ = fs::remove_file(&tmp);
        return Err(err.into());
    }
    if let Err(err) = fs::rename(&tmp, path) {
        let _ = fs::remove_file(&tmp);
        return Err(err.into());
    }
    Ok(())
}

fn save_map(path: &Path, map: &Map<String, Value>) -> Result<()> {
    atomic_write(path, &serde_json::to_string_pretty(map)?)
}
