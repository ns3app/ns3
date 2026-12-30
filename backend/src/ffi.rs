use std::{
    cell::RefCell,
    ffi::{CStr, CString, c_char},
    panic::{AssertUnwindSafe, catch_unwind},
    path::Path,
    ptr,
};

use serde_json::{Value, json};

use crate::{
    error::{Ns3Error, Result},
    host::ExtensionHost,
    package::{self, InstallRequest, InstallSource},
    registry::{self, RegistryEntry},
    settings,
    trust::TrustTier,
};

thread_local! {
    static LAST_ERROR: RefCell<String> = const { RefCell::new(String::new()) };
}

/// Opaque handle owned by the caller (Flutter keeps the pointer).
pub struct Ns3Handle {
    host: ExtensionHost,
}

fn set_last_error(message: &str) {
    LAST_ERROR.with(|slot| *slot.borrow_mut() = message.to_string());
}

fn to_c_string(value: String) -> *mut c_char {
    let cleaned = value.replace('\0', " ");
    match CString::new(cleaned) {
        Ok(text) => text.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

/// # Safety
/// `pointer` must be null or a valid NUL-terminated string.
unsafe fn read_c(pointer: *const c_char) -> Result<String> {
    if pointer.is_null() {
        return Err(Ns3Error::new("null pointer"));
    }
    let text = unsafe { CStr::from_ptr(pointer) };
    text.to_str()
        .map(str::to_string)
        .map_err(|_| Ns3Error::new("invalid utf-8"))
}

fn panic_envelope() -> *mut c_char {
    to_c_string(json!({ "ok": false, "error": "internal native panic" }).to_string())
}

/// Last error message from the calling thread (used when `ns3_load` returns null).
#[unsafe(no_mangle)]
pub extern "C" fn ns3_last_error() -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        LAST_ERROR.with(|slot| to_c_string(slot.borrow().clone()))
    }))
    .unwrap_or_else(|_| ptr::null_mut())
}

/// Load an extension package. Returns null on failure; see `ns3_last_error`.
///
/// # Safety
/// Both pointers must be valid NUL-terminated UTF-8 strings.
#[unsafe(no_mangle)]
pub extern "C" fn ns3_load(
    extension_path: *const c_char,
    data_dir: *const c_char,
) -> *mut Ns3Handle {
    catch_unwind(AssertUnwindSafe(|| {
        let result = (|| -> Result<Ns3Handle> {
            let extension_path = unsafe { read_c(extension_path)? };
            let data_dir = unsafe { read_c(data_dir)? };
            let host = ExtensionHost::load(Path::new(&extension_path), Path::new(&data_dir))?;
            Ok(Ns3Handle { host })
        })();

        match result {
            Ok(handle) => Box::into_raw(Box::new(handle)),
            Err(error) => {
                set_last_error(&error.to_string());
                ptr::null_mut()
            }
        }
    }))
    .unwrap_or_else(|_| {
        set_last_error("internal native panic");
        ptr::null_mut()
    })
}

/// Call a registered extension function with JSON-encoded arguments.
///
/// Returns a JSON envelope: `{"ok":true,"data":...}` or
/// `{"ok":false,"error":"..."}`. Free it with `ns3_free_string`.
///
/// # Safety
/// `handle` must come from `ns3_load`, and both strings must be valid
/// NUL-terminated UTF-8.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_call(
    handle: *mut Ns3Handle,
    method: *const c_char,
    args_json: *const c_char,
) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let result = (|| -> Result<Value> {
            if handle.is_null() {
                return Err(Ns3Error::new("null handle"));
            }
            let handle = unsafe { &*handle };
            let method = unsafe { read_c(method)? };
            let args_text = unsafe { read_c(args_json)? };
            let args: Vec<Value> = serde_json::from_str(&args_text)?;
            handle.host.call(&method, &args)
        })();

        let envelope = match result {
            Ok(data) => json!({ "ok": true, "data": data }),
            Err(error) => json!({ "ok": false, "error": error.to_string() }),
        };
        to_c_string(envelope.to_string())
    }))
    .unwrap_or_else(|_| panic_envelope())
}

/// Apply settings overrides and re-run the extension's initialize hook.
///
/// Returns the same JSON envelope as `ns3_call`.
///
/// # Safety
/// `handle` must come from `ns3_load`, and `config_json` must be a valid
/// NUL-terminated UTF-8 JSON object.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_initialize(
    handle: *mut Ns3Handle,
    config_json: *const c_char,
) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let result = (|| -> Result<Value> {
            if handle.is_null() {
                return Err(Ns3Error::new("null handle"));
            }
            let handle = unsafe { &mut *handle };
            let config_text = unsafe { read_c(config_json)? };
            let config: Value = serde_json::from_str(&config_text)?;
            handle.host.initialize(config)
        })();

        let envelope = match result {
            Ok(data) => json!({ "ok": true, "data": data }),
            Err(error) => json!({ "ok": false, "error": error.to_string() }),
        };
        to_c_string(envelope.to_string())
    }))
    .unwrap_or_else(|_| panic_envelope())
}

/// Current extension settings as a JSON object.
///
/// # Safety
/// `handle` must come from `ns3_load`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_get_settings(handle: *mut Ns3Handle) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        if handle.is_null() {
            return to_c_string("{}".to_string());
        }
        let handle = unsafe { &*handle };
        to_c_string(handle.host.settings().to_string())
    }))
    .unwrap_or_else(|_| to_c_string("{}".to_string()))
}

/// Manifest of the loaded extension as JSON.
///
/// # Safety
/// `handle` must come from `ns3_load`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_manifest_json(handle: *mut Ns3Handle) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        if handle.is_null() {
            return to_c_string("{}".to_string());
        }
        let handle = unsafe { &*handle };
        match serde_json::to_string(handle.host.manifest()) {
            Ok(text) => to_c_string(text),
            Err(_) => to_c_string("{}".to_string()),
        }
    }))
    .unwrap_or_else(|_| to_c_string("{}".to_string()))
}

/// Free a string returned by this library.
///
/// # Safety
/// `pointer` must come from one of the string-returning functions and be
/// freed exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_free_string(pointer: *mut c_char) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if pointer.is_null() {
            return;
        }
        unsafe { drop(CString::from_raw(pointer)) };
    }));
}

/// Destroy an extension handle.
///
/// # Safety
/// `handle` must come from `ns3_load` and be destroyed exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_destroy(handle: *mut Ns3Handle) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if handle.is_null() {
            return;
        }
        unsafe { drop(Box::from_raw(handle)) };
    }));
}

/* ==========================================================================
 * Stateless package / registry / settings FFI (JSON-in, envelope-out)
 * ========================================================================*/

fn envelope(result: Result<Value>) -> *mut c_char {
    let envelope = match result {
        Ok(data) => json!({ "ok": true, "data": data }),
        Err(error) => json!({ "ok": false, "error": error.to_string() }),
    };
    to_c_string(envelope.to_string())
}

unsafe fn with_args(
    args_json: *const c_char,
    run: impl FnOnce(&Value) -> Result<Value>,
) -> *mut c_char {
    catch_unwind(AssertUnwindSafe(|| {
        let result = (|| -> Result<Value> {
            let text = unsafe { read_c(args_json)? };
            let args: Value = serde_json::from_str(&text)
                .map_err(|error| Ns3Error::new(format!("invalid FFI arguments: {error}")))?;
            if !args.is_object() {
                return Err(Ns3Error::new("FFI arguments must be a JSON object"));
            }
            run(&args)
        })();
        envelope(result)
    }))
    .unwrap_or_else(|_| panic_envelope())
}

fn required_str<'a>(args: &'a Value, keys: &[&str]) -> Result<&'a str> {
    for key in keys {
        if let Some(value) = args.get(*key).and_then(Value::as_str) {
            return Ok(value);
        }
    }
    Err(Ns3Error::new(format!(
        "missing required string argument `{}`",
        keys.join("`/`")
    )))
}

fn optional_str<'a>(args: &'a Value, key: &str) -> Option<&'a str> {
    args.get(key)
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
}

fn optional_bool(args: &Value, key: &str) -> Option<bool> {
    args.get(key).and_then(Value::as_bool)
}

fn string_list(args: &Value, key: &str) -> Vec<String> {
    args.get(key)
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .filter_map(Value::as_str)
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default()
}

fn parse_install_source(value: Option<&str>) -> Result<InstallSource> {
    match value.unwrap_or("local").to_ascii_lowercase().as_str() {
        "bundled" => Ok(InstallSource::Bundled),
        "local" => Ok(InstallSource::Local),
        "registry" => Ok(InstallSource::Registry),
        other => Err(Ns3Error::new(format!(
            "unknown install source `{other}` (expected bundled, local or registry)"
        ))),
    }
}

fn arg_manifest_and_data_dir(
    extensions_dir: &Path,
    data_root: &Path,
    name: &str,
) -> Result<(crate::manifest::Manifest, std::path::PathBuf)> {
    let store = package::InstalledStore::load(extensions_dir)?;
    let installed = store
        .get(name)
        .ok_or_else(|| Ns3Error::new(format!("extension `{name}` is not installed")))?;
    let manifest = if installed.manifest.name.is_empty() {
        package::inspect_package(&installed.package_path(extensions_dir))?.manifest
    } else {
        installed.manifest.clone()
    };
    Ok((manifest, data_root.join(name)))
}

/// Inspect a `.ns3ext` package (or development directory).
///
/// Args: `{"path": "..."}` (also accepts `packagePath`).
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_pkg_inspect(args_json: *const c_char) -> *mut c_char {
    unsafe {
        with_args(args_json, |args| {
            let path = required_str(args, &["path", "packagePath"])?;
            let contents = package::inspect_package(Path::new(path))?;
            Ok(serde_json::to_value(contents)?)
        })
    }
}

/// Install or update a `.ns3ext` package after trust verification.
///
/// Args: `{packagePath, extensionsDir, expectedSha256?, signature?,
/// downloadUrl?, publicKeys?, minTrust?, source?, registryUrl?,
/// expectedName?, expectedVersion?, enabled?}`.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_pkg_install(args_json: *const c_char) -> *mut c_char {
    unsafe {
        with_args(args_json, |args| {
            let package_path = required_str(args, &["packagePath", "path"])?;
            let extensions_dir = required_str(args, &["extensionsDir"])?;
            let expected_sha256 = optional_str(args, "expectedSha256");
            let signature = optional_str(args, "signature");
            let download_url = optional_str(args, "downloadUrl").unwrap_or("");
            let public_keys = string_list(args, "publicKeys");
            let min_trust = match optional_str(args, "minTrust") {
                Some(value) => TrustTier::parse(value)?,
                None => TrustTier::Unverified,
            };
            let source = parse_install_source(optional_str(args, "source"))?;
            let registry_url = optional_str(args, "registryUrl").map(str::to_string);
            let expected_name = optional_str(args, "expectedName");
            let expected_version = optional_str(args, "expectedVersion");
            let enabled = optional_bool(args, "enabled");

            let outcome = package::install_package(InstallRequest {
                package_path: Path::new(package_path),
                extensions_dir: Path::new(extensions_dir),
                expected_sha256,
                signature,
                download_url,
                public_keys: &public_keys,
                min_trust,
                source,
                registry_url,
                expected_name,
                expected_version,
                enabled,
            })?;
            Ok(serde_json::to_value(outcome)?)
        })
    }
}

/// Uninstall an extension package (leaves extension data untouched).
///
/// Args: `{extensionsDir, name}`.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_pkg_uninstall(args_json: *const c_char) -> *mut c_char {
    unsafe {
        with_args(args_json, |args| {
            let extensions_dir = required_str(args, &["extensionsDir"])?;
            let name = required_str(args, &["name"])?;
            let removed = package::uninstall_package(Path::new(extensions_dir), name)?;
            Ok(json!({
                "removed": removed.is_some(),
                "extension": removed,
            }))
        })
    }
}

/// Enable or disable an installed extension without removing its package.
///
/// Args: `{extensionsDir, name, enabled}`.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_pkg_set_enabled(args_json: *const c_char) -> *mut c_char {
    unsafe {
        with_args(args_json, |args| {
            let extensions_dir = required_str(args, &["extensionsDir"])?;
            let name = required_str(args, &["name"])?;
            let enabled = args
                .get("enabled")
                .and_then(Value::as_bool)
                .ok_or_else(|| Ns3Error::new("missing boolean argument `enabled`"))?;
            let updated = package::set_extension_enabled(Path::new(extensions_dir), name, enabled)?;
            Ok(serde_json::to_value(updated)?)
        })
    }
}

/// List installed extensions.
///
/// Args: `{extensionsDir}`.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_pkg_list(args_json: *const c_char) -> *mut c_char {
    unsafe {
        with_args(args_json, |args| {
            let extensions_dir = required_str(args, &["extensionsDir"])?;
            let store = package::InstalledStore::load(Path::new(extensions_dir))?;
            Ok(json!({ "extensions": store.entries() }))
        })
    }
}

/// Fetch, validate and (when `extensionsDir` is given) cache a registry index.
///
/// Args: `{url, extensionsDir?}`.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_registry_fetch(args_json: *const c_char) -> *mut c_char {
    unsafe {
        with_args(args_json, |args| {
            let url = required_str(args, &["url"])?;
            let cache = match optional_str(args, "extensionsDir") {
                Some(extensions_dir) => {
                    registry::fetch_and_cache_registry(url, Path::new(extensions_dir))?
                }
                None => registry::RegistryCache {
                    url: url.to_string(),
                    fetched_at: chrono::Utc::now().to_rfc3339(),
                    index: registry::fetch_registry(url)?,
                },
            };
            Ok(serde_json::to_value(cache)?)
        })
    }
}

/// Read the last cached registry index, if any.
///
/// Args: `{extensionsDir}`.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_registry_cached(args_json: *const c_char) -> *mut c_char {
    unsafe {
        with_args(args_json, |args| {
            let extensions_dir = required_str(args, &["extensionsDir"])?;
            let cache = registry::load_cached_registry(Path::new(extensions_dir))?;
            Ok(json!({ "cache": cache }))
        })
    }
}

/// Download, verify and install a package from a registry index.
///
/// Args: `{extensionsDir, registryUrl?, id?, entry?, publicKeys?, minTrust?}`.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_registry_install(args_json: *const c_char) -> *mut c_char {
    unsafe {
        with_args(args_json, |args| {
            let extensions_dir = required_str(args, &["extensionsDir"])?;
            let public_keys = string_list(args, "publicKeys");
            let min_trust = match optional_str(args, "minTrust") {
                Some(value) => TrustTier::parse(value)?,
                None => TrustTier::Checksum,
            };

            let (registry_url, entry) = if let Some(raw_entry) = args.get("entry") {
                let entry: RegistryEntry = serde_json::from_value(raw_entry.clone())
                    .map_err(|error| Ns3Error::new(format!("invalid registry entry: {error}")))?;
                let registry_url = optional_str(args, "registryUrl")
                    .unwrap_or(&entry.url)
                    .to_string();
                (registry_url, entry)
            } else {
                let registry_url = required_str(args, &["registryUrl", "url"])?.to_string();
                let id = required_str(args, &["id", "name"])?;
                let index = registry::fetch_registry(&registry_url)?;
                let entry = index
                    .find(id)
                    .cloned()
                    .ok_or_else(|| Ns3Error::new(format!("registry has no entry `{id}`")))?;
                (registry_url, entry)
            };

            let outcome = registry::install_registry_entry(
                Path::new(extensions_dir),
                &registry_url,
                &entry,
                &public_keys,
                min_trust,
            )?;
            Ok(serde_json::to_value(outcome)?)
        })
    }
}

/// Write embedded audio tags, cover art and lyrics into a local file.
///
/// Args: `{path, track, coverPath?, coverBase64?, coverMime?, lyrics?}`.
/// Tags are written to a staged sibling file and atomically renamed over the
/// target only after a successful read-back verification.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_tag_write_audio(args_json: *const c_char) -> *mut c_char {
    unsafe {
        with_args(args_json, |args| {
            let request = crate::tagging::TagWriteRequest::from_json(args)?;
            crate::tagging::write_tags(&request)
        })
    }
}

/// Read embedded audio tags, cover art and lyrics from a local file.
///
/// Args: `{path}`.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_tag_read_audio(args_json: *const c_char) -> *mut c_char {
    unsafe {
        with_args(args_json, |args| {
            let path = required_str(args, &["path"])?;
            crate::tagging::read_tags(Path::new(path))
        })
    }
}

/// Read manifest-validated settings for an installed extension (secrets omitted).
///
/// Args: `{extensionsDir, name, dataRoot}`.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_settings_read(args_json: *const c_char) -> *mut c_char {
    unsafe {
        with_args(args_json, |args| {
            let extensions_dir = required_str(args, &["extensionsDir"])?;
            let data_root = required_str(args, &["dataRoot"])?;
            let name = required_str(args, &["name"])?;
            let (manifest, data_dir) =
                arg_manifest_and_data_dir(Path::new(extensions_dir), Path::new(data_root), name)?;
            Ok(settings::read_settings_payload(&manifest, &data_dir)?)
        })
    }
}

/// Validate and persist settings overrides for an installed extension.
///
/// Args: `{extensionsDir, name, dataRoot, overrides}`.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_settings_write(args_json: *const c_char) -> *mut c_char {
    unsafe {
        with_args(args_json, |args| {
            let extensions_dir = required_str(args, &["extensionsDir"])?;
            let data_root = required_str(args, &["dataRoot"])?;
            let name = required_str(args, &["name"])?;
            let overrides = args
                .get("overrides")
                .and_then(Value::as_object)
                .ok_or_else(|| Ns3Error::new("missing object argument `overrides`"))?;
            let (manifest, data_dir) =
                arg_manifest_and_data_dir(Path::new(extensions_dir), Path::new(data_root), name)?;
            Ok(settings::write_settings_payload(
                &manifest, &data_dir, overrides,
            )?)
        })
    }
}

/* ==========================================================================
 * Optional proxy pool FFI (extension `fetch()` only; TLS always verified)
 * ========================================================================*/

/// Configure the process-wide proxy mode used by extension `fetch()` requests.
///
/// Args: `{mode?: "off"|"free"|"custom", customUrl?, country?, directFallback?}`.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_proxy_configure(args_json: *const c_char) -> *mut c_char {
    unsafe { with_args(args_json, crate::proxy::configure) }
}

/// Read the current proxy mode, active proxy, and verified pool summary.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_proxy_status(args_json: *const c_char) -> *mut c_char {
    unsafe { with_args(args_json, |_| Ok(crate::proxy::status())) }
}

/// Scrape freeproxy sources, verify HTTPS connectivity, and refresh the pool.
///
/// Args: `{country?, maxCandidates?}`.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_proxy_refresh(args_json: *const c_char) -> *mut c_char {
    unsafe {
        with_args(args_json, |args| {
            let country = args.get("country").and_then(Value::as_str);
            let max_candidates = args
                .get("maxCandidates")
                .and_then(Value::as_u64)
                .map(|v| v as usize);
            crate::proxy::refresh_pool(country, max_candidates)
        })
    }
}

/// Test a custom proxy URL (or the currently active proxy) over HTTPS.
///
/// Args: `{url?}`.
///
/// # Safety
/// `args_json` must be a valid NUL-terminated UTF-8 JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ns3_proxy_test(args_json: *const c_char) -> *mut c_char {
    unsafe {
        with_args(args_json, |args| {
            let url = optional_str(args, "url");
            crate::proxy::test_proxy(url)
        })
    }
}
