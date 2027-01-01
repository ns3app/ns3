use std::{
    fs,
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};

use base64::{Engine as _, engine::general_purpose::STANDARD as B64};
use hmac::{Hmac, KeyInit, Mac};
use md5::Md5;
use rquickjs::{Ctx, Function, Value as JsValue};
use serde_json::{Map, Value, json};
use sha1::Sha1;
use sha2::{Digest, Sha256};

use crate::{
    env::{Env, lock},
    error::{Ns3Error, Result},
    host::format_js_error,
};

/// Install the native functions used by `prelude.js`.
pub fn install(ctx: &Ctx<'_>, env: Arc<Env>) -> rquickjs::Result<()> {
    let globals = ctx.globals();

    {
        let env = env.clone();
        globals.set(
            "__native_http",
            Function::new(
                ctx.clone(),
                move |method: String,
                      url: String,
                      body: Option<String>,
                      headers_json: String|
                      -> String {
                    match http_request(&env, &method, &url, body, &headers_json) {
                        Ok(value) => value.to_string(),
                        Err(error) => json!({ "error": error.to_string() }).to_string(),
                    }
                },
            ),
        )?;
    }

    {
        let env = env.clone();
        globals.set(
            "__native_clear_cookies",
            Function::new(ctx.clone(), move || {
                env.cookies.clear();
            }),
        )?;
    }

    {
        let env = env.clone();
        globals.set(
            "__native_storage",
            Function::new(
                ctx.clone(),
                move |op: String, key: String, value: Option<String>| -> Option<String> {
                    if !env.manifest.permissions.storage {
                        log_line(
                            &env,
                            "warn",
                            "storage access denied: extension does not have 'storage' permission",
                        );
                        return None;
                    }
                    match op.as_str() {
                        "get" => lock(&env.storage).get(&key).map(Value::to_string),
                        "set" => {
                            let parsed = value
                                .and_then(|text| serde_json::from_str(&text).ok())
                                .unwrap_or(Value::Null);
                            lock(&env.storage).insert(key, parsed);
                            if let Err(error) = env.save_storage() {
                                log_line(&env, "error", &format!("storage save failed: {error}"));
                            }
                            None
                        }
                        "remove" => {
                            lock(&env.storage).remove(&key);
                            if let Err(error) = env.save_storage() {
                                log_line(&env, "error", &format!("storage save failed: {error}"));
                            }
                            None
                        }
                        _ => None,
                    }
                },
            ),
        )?;
    }

    {
        let env = env.clone();
        globals.set(
            "__native_credentials",
            Function::new(
                ctx.clone(),
                move |op: String, key: String, value: Option<String>| -> Option<String> {
                    match op.as_str() {
                        "get" => lock(&env.credentials).get(&key).map(Value::to_string),
                        "has" => lock(&env.credentials).get(&key).map(|_| "true".to_string()),
                        "set" => {
                            let parsed = value
                                .and_then(|text| serde_json::from_str(&text).ok())
                                .unwrap_or(Value::Null);
                            lock(&env.credentials).insert(key, parsed);
                            if let Err(error) = env.save_credentials() {
                                log_line(
                                    &env,
                                    "error",
                                    &format!("credentials save failed: {error}"),
                                );
                            }
                            None
                        }
                        "remove" => {
                            lock(&env.credentials).remove(&key);
                            if let Err(error) = env.save_credentials() {
                                log_line(
                                    &env,
                                    "error",
                                    &format!("credentials save failed: {error}"),
                                );
                            }
                            None
                        }
                        _ => None,
                    }
                },
            ),
        )?;
    }

    install_file_native(ctx, env.clone())?;

    {
        let env = env.clone();
        globals.set(
            "__native_log",
            Function::new(ctx.clone(), move |level: String, message: String| {
                log_line(&env, &level, &message);
            }),
        )?;
    }

    globals.set(
        "__native_crypto",
        Function::new(
            ctx.clone(),
            |op: String, data: String, key: String| -> String {
                crypto(&op, &data, &key).unwrap_or_default()
            },
        ),
    )?;

    globals.set(
        "__native_gobackend",
        Function::new(ctx.clone(), |op: String, args_json: String| -> String {
            gobackend(&op, &args_json)
        }),
    )?;

    {
        let env = env.clone();
        globals.set(
            "__native_auth",
            Function::new(
                ctx.clone(),
                move |op: String, args_json: String| -> String {
                    crate::auth::auth_op(&env, &op, &args_json)
                        .unwrap_or_else(|error| json!({ "error": error.to_string() }).to_string())
                },
            ),
        )?;
    }

    Ok(())
}

fn install_file_native<'js>(ctx: &Ctx<'js>, env: Arc<Env>) -> rquickjs::Result<()> {
    let globals = ctx.globals();
    globals.set(
        "__native_file",
        Function::new(
            ctx.clone(),
            move |ctx: Ctx<'js>,
                  op: String,
                  path: String,
                  data: Option<String>,
                  on_progress: Option<Function<'js>>|
                  -> String {
                match file_op(&env, &ctx, &op, &path, data, on_progress.as_ref()) {
                    Ok(value) => value.to_string(),
                    Err(error) => json!({ "error": error.to_string() }).to_string(),
                }
            },
        ),
    )?;
    Ok(())
}

/* ==========================================================================
 * HTTP
 * ========================================================================*/

fn send_once(
    client: &reqwest::blocking::Client,
    method: &reqwest::Method,
    url: &str,
    headers: &[(String, String)],
    body: Option<&str>,
    timeout: Duration,
) -> std::result::Result<reqwest::blocking::Response, reqwest::Error> {
    let mut request = client.request(method.clone(), url).timeout(timeout);
    for (key, value) in headers {
        request = request.header(key, value);
    }
    if let Some(body) = body {
        request = request.body(body.to_string());
    }
    request.send()
}

/// Apple credential endpoints must always be reached directly so sensitive
/// Authorization/Cookie/Media-User-Token headers never traverse a free or
/// user-configured proxy (and never get replayed across proxy candidates).
pub(crate) fn is_apple_host_url(url: &str) -> bool {
    let Ok(parsed) = reqwest::Url::parse(url) else {
        return false;
    };
    let host = parsed
        .host_str()
        .unwrap_or("")
        .trim_end_matches('.')
        .to_ascii_lowercase();
    if host.is_empty() {
        return false;
    }
    const APPLE_DOMAINS: &[&str] = &["apple.com", "itunes.com", "mzstatic.com"];
    APPLE_DOMAINS.iter().any(|domain| {
        host == *domain
            || host
                .strip_suffix(domain)
                .is_some_and(|prefix| prefix.ends_with('.'))
    })
}

pub(crate) fn send_with_proxy(
    env: &Env,
    method: &reqwest::Method,
    url: &str,
    headers: &[(String, String)],
    body: Option<&str>,
) -> Result<reqwest::blocking::Response> {
    let is_idempotent = matches!(
        *method,
        reqwest::Method::GET | reqwest::Method::HEAD | reqwest::Method::OPTIONS
    );
    // Apple hosts carry account credentials and signed Apple responses. Always
    // connect directly, ignoring Off/Free/Custom proxy routing.
    if is_apple_host_url(url) {
        return Ok(send_once(
            &env.client,
            method,
            url,
            headers,
            body,
            Duration::from_secs(30),
        )?);
    }
    let routing = crate::proxy::prepare_routing();
    match routing.mode {
        crate::proxy::ProxyMode::Off => Ok(send_once(
            &env.client,
            method,
            url,
            headers,
            body,
            Duration::from_secs(30),
        )?),
        crate::proxy::ProxyMode::Custom => {
            if routing.custom_url.is_empty() {
                return Ok(send_once(
                    &env.client,
                    method,
                    url,
                    headers,
                    body,
                    Duration::from_secs(30),
                )?);
            }
            let client = env.proxied_client(&routing.custom_url)?;
            match send_once(&client, method, url, headers, body, Duration::from_secs(15)) {
                Ok(resp) => Ok(resp),
                Err(err) if routing.direct_fallback && is_idempotent => {
                    crate::proxy::mark_proxy_failed(
                        &routing.custom_url,
                        &err.to_string().replace(
                            &routing.custom_url,
                            &crate::proxy::redact_proxy_url(&routing.custom_url),
                        ),
                    );
                    Ok(send_once(
                        &env.client,
                        method,
                        url,
                        headers,
                        body,
                        Duration::from_secs(30),
                    )?)
                }
                Err(err) => {
                    let safe = err.to_string().replace(
                        &routing.custom_url,
                        &crate::proxy::redact_proxy_url(&routing.custom_url),
                    );
                    crate::proxy::mark_proxy_failed(&routing.custom_url, &safe);
                    Err(Ns3Error::new(format!("proxied request failed: {safe}")))
                }
            }
        }
        crate::proxy::ProxyMode::Free => {
            let mut last_err: Option<Ns3Error> = None;
            let mut fallback_resp: Option<reqwest::blocking::Response> = None;
            let total = routing.free_candidates.len();
            for (idx, candidate) in routing.free_candidates.iter().enumerate() {
                let client = match env.proxied_client(&candidate.url) {
                    Ok(c) => c,
                    Err(err) => {
                        last_err = Some(err);
                        continue;
                    }
                };
                match send_once(&client, method, url, headers, body, Duration::from_secs(15)) {
                    Ok(resp) => {
                        let code = resp.status().as_u16();
                        if code == 407 {
                            crate::proxy::mark_proxy_failed(
                                &candidate.url,
                                "proxy auth required (HTTP 407)",
                            );
                            last_err = Some(Ns3Error::new("proxy returned HTTP 407"));
                            if is_idempotent {
                                continue;
                            }
                            return Ok(resp);
                        }
                        // Retry geo-blocked (403) idempotent requests when
                        // another proxy exists. Never replay a 429 across
                        // proxies: it is an upstream rate-limit signal and
                        // replaying only amplifies the load.
                        if is_idempotent && code == 403 && idx + 1 < total {
                            fallback_resp = Some(resp);
                            continue;
                        }
                        crate::proxy::mark_proxy_ok(candidate);
                        return Ok(resp);
                    }
                    Err(err) => {
                        let safe = err.to_string().replace(
                            &candidate.url,
                            &crate::proxy::redact_proxy_url(&candidate.url),
                        );
                        crate::proxy::mark_proxy_failed(&candidate.url, &safe);
                        last_err = Some(Ns3Error::new(format!("proxied request failed: {safe}")));
                        if !is_idempotent {
                            break;
                        }
                    }
                }
            }
            if let Some(resp) = fallback_resp {
                return Ok(resp);
            }
            if routing.direct_fallback && is_idempotent {
                return Ok(send_once(
                    &env.client,
                    method,
                    url,
                    headers,
                    body,
                    Duration::from_secs(30),
                )?);
            }
            Err(last_err.unwrap_or_else(|| {
                Ns3Error::new(
                    "no working free proxies available (refresh pool or enable direct fallback)",
                )
            }))
        }
    }
}

const MAX_HTTP_BODY_BYTES: usize = 8 * 1024 * 1024;
const MAX_FILE_READ_BYTES: usize = 16 * 1024 * 1024;
const MAX_LOG_LINE_BYTES: usize = 16 * 1024;

fn http_request(
    env: &Env,
    method: &str,
    url: &str,
    body: Option<String>,
    headers_json: &str,
) -> Result<Value> {
    check_domain(env, url)?;

    let method = reqwest::Method::from_bytes(method.as_bytes())
        .map_err(|_| Ns3Error::new(format!("invalid HTTP method: {method}")))?;

    let raw_headers: Map<String, Value> = serde_json::from_str(headers_json).unwrap_or_default();
    let headers: Vec<(String, String)> = raw_headers
        .into_iter()
        .filter_map(|(k, v)| v.as_str().map(|s| (k, s.to_string())))
        .collect();

    let response = send_with_proxy(env, &method, url, &headers, body.as_deref())?;
    validate_redirect_response(env, url, &response)?;
    let status = response.status();
    let response_headers = response.headers().clone();
    let mut raw_body = Vec::new();
    response
        .take(MAX_HTTP_BODY_BYTES as u64 + 1)
        .read_to_end(&mut raw_body)?;
    if raw_body.len() > MAX_HTTP_BODY_BYTES {
        return Err(Ns3Error::new(format!(
            "HTTP response exceeds {MAX_HTTP_BODY_BYTES} byte limit"
        )));
    }
    let text = String::from_utf8_lossy(&raw_body).into_owned();

    let mut header_map = Map::new();
    for (name, value) in response_headers.iter() {
        let key = name.as_str().to_string();
        let value = value.to_str().unwrap_or("").to_string();
        match header_map.get_mut(&key) {
            Some(existing) if existing.is_array() => {
                if let Some(array) = existing.as_array_mut() {
                    array.push(Value::String(value));
                }
            }
            Some(existing) => {
                let previous = existing.take();
                *existing = json!([previous, value]);
            }
            None => {
                header_map.insert(key, Value::String(value));
            }
        }
    }

    Ok(json!({
        "statusCode": status.as_u16(),
        "status": status.as_u16(),
        "ok": status.is_success(),
        "body": text,
        "headers": header_map,
    }))
}

/// reqwest's redirect layer skips its policy when a `Location` value cannot be
/// converted to an HTTP URI (for example `file:///...`). Reject any redirect
/// response that survives to this point so non-HTTP schemes and disallowed
/// hosts can never be silently returned to an extension.
pub(crate) fn validate_redirect_response(
    env: &Env,
    base_url: &str,
    response: &reqwest::blocking::Response,
) -> Result<()> {
    if !response.status().is_redirection() {
        return Ok(());
    }
    let Some(location) = response.headers().get(reqwest::header::LOCATION) else {
        return Ok(());
    };
    let location = location
        .to_str()
        .map_err(|_| Ns3Error::new("redirect with invalid Location header"))?;
    let next = reqwest::Url::parse(base_url)
        .and_then(|base| base.join(location))
        .map_err(|error| Ns3Error::new(format!("invalid redirect Location: {error}")))?;
    match next.scheme() {
        "http" | "https" => {}
        scheme => {
            return Err(Ns3Error::new(format!(
                "redirect to unsupported URL scheme `{scheme}`"
            )));
        }
    }
    let host = next.host_str().unwrap_or("").to_lowercase();
    if !env.manifest.allows_domain(&host) {
        return Err(Ns3Error::new(format!(
            "redirect to disallowed domain `{host}` (network access denied)"
        )));
    }
    Err(Ns3Error::new(format!(
        "redirect was not followed (status {}): too many redirects or invalid Location",
        response.status().as_u16()
    )))
}

pub(crate) fn check_domain(env: &Env, url: &str) -> Result<()> {
    let parsed = reqwest::Url::parse(url)
        .map_err(|error| Ns3Error::new(format!("invalid URL {url}: {error}")))?;
    match parsed.scheme() {
        "http" | "https" => {}
        scheme => {
            return Err(Ns3Error::new(format!(
                "Permission denied for URL scheme {scheme}"
            )));
        }
    }
    let host = parsed.host_str().unwrap_or("").to_lowercase();
    if env.manifest.allows_domain(&host) {
        Ok(())
    } else {
        Err(Ns3Error::new(format!(
            "Permission denied for domain {host} (network access denied)"
        )))
    }
}

/* ==========================================================================
 * File API
 * ========================================================================*/

fn file_op<'js>(
    env: &Env,
    ctx: &Ctx<'js>,
    op: &str,
    path: &str,
    data: Option<String>,
    on_progress: Option<&Function<'js>>,
) -> Result<Value> {
    if !env.manifest.permissions.file {
        return Err(Ns3Error::new(
            "file access denied: extension does not have 'file' permission",
        ));
    }

    match op {
        "exists" => {
            let path = env.resolve_path(path)?;
            Ok(json!({ "exists": path.exists() }))
        }
        "read" => {
            let path = env.resolve_path(path)?;
            let mut file = fs::File::open(path)?;
            let mut bytes = Vec::new();
            std::io::Read::by_ref(&mut file)
                .take(MAX_FILE_READ_BYTES as u64 + 1)
                .read_to_end(&mut bytes)?;
            if bytes.len() > MAX_FILE_READ_BYTES {
                return Err(Ns3Error::new(format!(
                    "file exceeds {MAX_FILE_READ_BYTES} byte read limit"
                )));
            }
            let text = String::from_utf8(bytes)
                .map_err(|_| Ns3Error::new("file is not valid UTF-8"))?;
            Ok(json!({ "data": text }))
        }
        "write" => {
            let path = env.resolve_path(path)?;
            if let Some(parent) = path.parent() {
                fs::create_dir_all(parent)?;
            }
            fs::write(&path, data.unwrap_or_default())?;
            Ok(json!({ "success": true }))
        }
        "delete" => {
            let path = env.resolve_path(path)?;
            if path.exists() {
                fs::remove_file(path)?;
            }
            Ok(json!({ "success": true }))
        }
        "download" => {
            let options: Value = serde_json::from_str(&data.unwrap_or_else(|| "{}".to_string()))
                .unwrap_or_else(|_| json!({}));
            let url = options
                .get("url")
                .and_then(Value::as_str)
                .ok_or_else(|| Ns3Error::new("missing download url"))?;
            check_domain(env, url)?;

            let target = env.resolve_path(path)?;
            let dl_headers: Vec<(String, String)> = options
                .get("headers")
                .and_then(Value::as_object)
                .map(|map| {
                    map.iter()
                        .filter_map(|(k, v)| v.as_str().map(|s| (k.clone(), s.to_string())))
                        .collect()
                })
                .unwrap_or_default();
            let mut response = send_with_proxy(
                env,
                &reqwest::Method::GET,
                url,
                &dl_headers,
                None,
            )?;
            validate_redirect_response(env, url, &response)?;
            let status = response.status();
            if !status.is_success() {
                return Err(Ns3Error::new(format!(
                    "download failed: HTTP {}",
                    status.as_u16()
                )));
            }
            let total = response.content_length();
            let (partial, mut file) = PartialFile::create(&target)?;
            let mut buffer = vec![0u8; 64 * 1024];
            let mut received: u64 = 0;
            let mut failure: Option<Ns3Error> = None;

            loop {
                match response.read(&mut buffer) {
                    Ok(0) => break,
                    Ok(count) => {
                        if let Err(error) = file.write_all(&buffer[..count]) {
                            failure = Some(error.into());
                            break;
                        }
                        received += count as u64;
                        if let Some(callback) = on_progress {
                            match callback
                                .call::<_, JsValue>((received as f64, total.unwrap_or(0) as f64))
                            {
                                Ok(value) => {
                                    if value.as_bool() == Some(false) {
                                        failure = Some(Ns3Error::new("download cancelled"));
                                        break;
                                    }
                                }
                                Err(error) => {
                                    failure = Some(Ns3Error::new(format!(
                                        "download progress callback failed: {}",
                                        format_js_error(ctx, error)
                                    )));
                                    break;
                                }
                            }
                        }
                    }
                    Err(error) => {
                        failure = Some(error.into());
                        break;
                    }
                }
            }

            if let Err(error) = file.flush() {
                if failure.is_none() {
                    failure = Some(error.into());
                }
            }
            drop(file);
            if let Some(error) = failure {
                return Err(error);
            }
            partial.commit(&target)?;
            Ok(json!({ "success": true, "file_path": target.to_string_lossy() }))
        }
        _ => Err(Ns3Error::new(format!("unknown file operation: {op}"))),
    }
}

static DOWNLOAD_TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

/// Tracks a `.part` temporary download file so failures/cancellation remove it.
struct PartialFile {
    path: PathBuf,
    committed: bool,
}

impl PartialFile {
    fn create(target: &Path) -> Result<(Self, fs::File)> {
        let parent = target
            .parent()
            .ok_or_else(|| Ns3Error::new("invalid download path"))?;
        fs::create_dir_all(parent)?;
        let base = target
            .file_name()
            .and_then(|name| name.to_str())
            .unwrap_or("download");
        let counter = DOWNLOAD_TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
        let temp_path = parent.join(format!(".{base}.{}.{}.part", std::process::id(), counter));
        let file = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temp_path)?;
        Ok((
            Self {
                path: temp_path,
                committed: false,
            },
            file,
        ))
    }

    fn commit(mut self, target: &Path) -> Result<()> {
        fs::rename(&self.path, target)?;
        self.committed = true;
        Ok(())
    }
}

impl Drop for PartialFile {
    fn drop(&mut self) {
        if !self.committed {
            let _ = fs::remove_file(&self.path);
        }
    }
}

/* ==========================================================================
 * Logging
 * ========================================================================*/

fn debug_enabled(env: &Env) -> bool {
    env.debug_enabled()
}

fn log_line(env: &Env, level: &str, message: &str) {
    let bounded_msg = if message.len() > MAX_LOG_LINE_BYTES {
        let mut end = MAX_LOG_LINE_BYTES;
        while !message.is_char_boundary(end) {
            end -= 1;
        }
        format!("{}... [truncated]", &message[..end])
    } else {
        message.to_string()
    };
    if debug_enabled(env) || level == "warn" || level == "error" {
        eprintln!("[{}] [{}] {}", env.manifest.name, level, bounded_msg);
    }
    let stamp = chrono::Local::now().format("%Y-%m-%d %H:%M:%S");
    let line = format!("{stamp} {level}: {bounded_msg}\n");
    let path = env.data_dir.join("ns3.log");
    // Keep the extension log bounded so it can never grow without limit.
    if let Ok(metadata) = fs::metadata(&path) {
        if metadata.len() > 1024 * 1024 {
            let backup = env.data_dir.join("ns3.log.1");
            let _ = fs::remove_file(&backup);
            let _ = fs::rename(&path, &backup);
        }
    }
    if let Ok(mut file) = fs::OpenOptions::new().create(true).append(true).open(path) {
        let _ = file.write_all(line.as_bytes());
    }
}

/* ==========================================================================
 * Crypto
 * ========================================================================*/

fn crypto(op: &str, data: &str, key: &str) -> Option<String> {
    match op {
        "md5" => {
            let mut hasher = Md5::new();
            hasher.update(data.as_bytes());
            Some(hex(&hasher.finalize()))
        }
        "sha256" => {
            let mut hasher = Sha256::new();
            hasher.update(data.as_bytes());
            Some(hex(&hasher.finalize()))
        }
        "hmacSHA256" | "hmacSHA256B64" => {
            let mut mac = Hmac::<Sha256>::new_from_slice(key.as_bytes()).ok()?;
            mac.update(data.as_bytes());
            let result = mac.finalize().into_bytes();
            if op.ends_with("B64") {
                Some(B64.encode(result))
            } else {
                Some(hex(&result))
            }
        }
        "hmacSHA1B64" => {
            let key_bytes = B64.decode(key).ok()?;
            let data_bytes = B64.decode(data).ok()?;
            let mut mac = Hmac::<Sha1>::new_from_slice(&key_bytes).ok()?;
            mac.update(&data_bytes);
            Some(B64.encode(mac.finalize().into_bytes()))
        }
        _ => None,
    }
}

fn hex(bytes: &[u8]) -> String {
    const CHARS: &[u8] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        out.push(CHARS[(byte >> 4) as usize] as char);
        out.push(CHARS[(byte & 15) as usize] as char);
    }
    out
}

/* ==========================================================================
 * Go backend helpers
 * ========================================================================*/

fn gobackend(op: &str, args_json: &str) -> String {
    let args: Value = serde_json::from_str(args_json).unwrap_or_else(|_| json!([]));
    let list = args.as_array().cloned().unwrap_or_default();

    match op {
        "sanitize" => sanitize_filename(list.first().and_then(Value::as_str).unwrap_or("audio")),
        "localTime" => local_time().to_string(),
        "buildFilename" => {
            let template = list.first().and_then(Value::as_str).unwrap_or("");
            let metadata = list.get(1).cloned().unwrap_or_else(|| json!({}));
            build_filename(template, &metadata)
        }
        _ => json!({ "error": format!("unknown gobackend operation: {op}") }).to_string(),
    }
}

fn sanitize_filename(name: &str) -> String {
    let mut out = String::with_capacity(name.len());
    for character in name.chars() {
        match character {
            '\\' | '/' | ':' | '*' | '?' | '"' | '<' | '>' | '|' => out.push('_'),
            c if c.is_control() => out.push('_'),
            c => out.push(c),
        }
    }
    let trimmed = out.trim().trim_matches('.');
    if trimmed.is_empty() {
        "audio".to_string()
    } else {
        trimmed.to_string()
    }
}

fn local_time() -> Value {
    use chrono::{Datelike, Local, Timelike};

    let now = Local::now();
    let offset_seconds = now.offset().local_minus_utc();
    json!({
        "year": now.year(),
        "month": now.month(),
        "day": now.day(),
        "hour": now.hour(),
        "minute": now.minute(),
        "second": now.second(),
        "weekday": now.weekday().num_days_from_sunday(),
        "offsetMinutes": -(offset_seconds / 60),
        "timezone": std::env::var("TZ").unwrap_or_else(|_| "Local".to_string()),
        "timestamp": now.timestamp(),
    })
}

fn build_filename(template: &str, metadata: &Value) -> String {
    let chars: Vec<char> = template.chars().collect();
    let mut out = String::new();
    let mut index = 0;
    while index < chars.len() {
        if chars[index] == '{' {
            if let Some(end) = chars[index..].iter().position(|c| *c == '}') {
                let key: String = chars[index + 1..index + end].iter().collect();
                if let Some(value) = metadata.get(&key) {
                    out.push_str(&match value {
                        Value::String(text) => text.clone(),
                        other => other.to_string(),
                    });
                    index += end + 1;
                    continue;
                }
            }
        }
        out.push(chars[index]);
        index += 1;
    }
    sanitize_filename(&out)
}

#[cfg(test)]
mod tests {
    use super::is_apple_host_url;

    #[test]
    fn detects_apple_credential_and_media_hosts() {
        assert!(is_apple_host_url("https://amp-api.music.apple.com/v1/me/storefront"));
        assert!(is_apple_host_url("https://api.music.apple.com/v1/play/assets"));
        assert!(is_apple_host_url("https://beta.music.apple.com/"));
        assert!(is_apple_host_url("https://music.apple.com/us/album/1"));
        assert!(is_apple_host_url("https://play.itunes.apple.com/license"));
        assert!(is_apple_host_url("https://audio-ssl.itunes.apple.com/segment"));
        assert!(is_apple_host_url("https://is1-ssl.mzstatic.com/image.png"));
        assert!(is_apple_host_url("https://apple.com/"));
    }

    #[test]
    fn rejects_spoofed_or_non_apple_hosts() {
        assert!(!is_apple_host_url("https://notapple.com/"));
        assert!(!is_apple_host_url("https://apple.com.evil.example/"));
        assert!(!is_apple_host_url("https://evilapple.com/"));
        assert!(!is_apple_host_url("https://api.music.apple.com.evil.example/"));
        assert!(!is_apple_host_url("https://example.com/apple.com"));
        assert!(!is_apple_host_url("not a url"));
        assert!(!is_apple_host_url(""));
    }
}
