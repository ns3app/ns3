//! Optional proxy pool and custom proxy manager for extension `fetch()` calls.
//!
//! Public proxy list endpoints are adapted from CharlesPikachu/freeproxy
//! (Apache License 2.0: https://github.com/CharlesPikachu/freeproxy).
//!
//! Security notes:
//! - Disabled (`ProxyMode::Off`) by default.
//! - TLS certificate verification (`rustls` + Mozilla roots) is ALWAYS kept on.
//! - Only public IP addresses are accepted from scraped lists (prevents SSRF
//!   to loopback/LAN/link-local addresses).
//! - Credentials embedded in custom proxy URLs are redacted in logs/status.

use std::{
    collections::{HashMap, HashSet},
    net::{IpAddr, Ipv4Addr},
    sync::{Mutex, OnceLock, RwLock},
    thread,
    time::{Duration, Instant},
};

use reqwest::Url;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::{
    env::tls_client_config,
    error::{Ns3Error, Result},
};

const SOURCE_TIMEOUT: Duration = Duration::from_secs(8);
const PROBE_CONNECT_TIMEOUT: Duration = Duration::from_secs(3);
const PROBE_TIMEOUT: Duration = Duration::from_secs(4);
const PROBE_URL: &str = "https://www.gstatic.com/generate_204";
const PROBE_CONCURRENCY: usize = 6;
const DEFAULT_MAX_CANDIDATES: usize = 30;
const MAX_VERIFIED_POOL: usize = 20;
const POOL_TTL: Duration = Duration::from_secs(15 * 60);
const FAILED_REFRESH_COOLDOWN: Duration = Duration::from_secs(60);
const BAD_PROXY_COOLDOWN: Duration = Duration::from_secs(3 * 60);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "lowercase")]
pub enum ProxyMode {
    #[default]
    Off,
    Free,
    Custom,
}

impl ProxyMode {
    pub fn parse(raw: &str) -> Result<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "off" | "none" | "disabled" | "" => Ok(Self::Off),
            "free" | "auto" | "freeproxy" => Ok(Self::Free),
            "custom" | "manual" => Ok(Self::Custom),
            other => Err(Ns3Error::new(format!("unsupported proxy mode `{other}`"))),
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Off => "off",
            Self::Free => "free",
            Self::Custom => "custom",
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProxyCandidate {
    pub url: String,
    pub scheme: String,
    pub host: String,
    pub port: u16,
    pub source: String,
    #[serde(default)]
    pub country: String,
    #[serde(default)]
    pub anonymity: String,
    #[serde(default)]
    pub supports_https: bool,
    pub latency_ms: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceFetchStat {
    pub name: String,
    pub fetched: usize,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Debug, Clone)]
pub struct ProxyConfig {
    pub mode: ProxyMode,
    pub custom_url: String,
    pub country: String,
    pub direct_fallback: bool,
}

impl Default for ProxyConfig {
    fn default() -> Self {
        Self {
            mode: ProxyMode::Off,
            custom_url: String::new(),
            country: String::new(),
            direct_fallback: true,
        }
    }
}

struct ProxyState {
    config: ProxyConfig,
    pool: Vec<ProxyCandidate>,
    cursor: usize,
    cooldown_until: HashMap<String, Instant>,
    active_proxy: Option<ProxyCandidate>,
    last_refreshed_at: Option<String>,
    last_refreshed_instant: Option<Instant>,
    last_refresh_attempt: Option<Instant>,
    last_error: Option<String>,
    sources: Vec<SourceFetchStat>,
    raw_candidate_count: usize,
    tested_count: usize,
}

impl Default for ProxyState {
    fn default() -> Self {
        Self {
            config: ProxyConfig::default(),
            pool: Vec::new(),
            cursor: 0,
            cooldown_until: HashMap::new(),
            active_proxy: None,
            last_refreshed_at: None,
            last_refreshed_instant: None,
            last_refresh_attempt: None,
            last_error: None,
            sources: Vec::new(),
            raw_candidate_count: 0,
            tested_count: 0,
        }
    }
}

static STATE: OnceLock<RwLock<ProxyState>> = OnceLock::new();
static REFRESH_LOCK: OnceLock<Mutex<()>> = OnceLock::new();

fn state() -> &'static RwLock<ProxyState> {
    STATE.get_or_init(|| RwLock::new(ProxyState::default()))
}

fn refresh_lock() -> &'static Mutex<()> {
    REFRESH_LOCK.get_or_init(|| Mutex::new(()))
}

fn read_state() -> std::sync::RwLockReadGuard<'static, ProxyState> {
    state().read().unwrap_or_else(|e| e.into_inner())
}

fn write_state() -> std::sync::RwLockWriteGuard<'static, ProxyState> {
    state().write().unwrap_or_else(|e| e.into_inner())
}

/* -------------------------------------------------------------------------- */
/* Public control API                                                         */
/* -------------------------------------------------------------------------- */

pub fn configure(args: &Value) -> Result<Value> {
    let mut next_mode = None;
    if let Some(raw) = args.get("mode").and_then(Value::as_str) {
        next_mode = Some(ProxyMode::parse(raw)?);
    }

    let mut next_custom = None;
    if let Some(raw) = args.get("customUrl").and_then(Value::as_str) {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            next_custom = Some(String::new());
        } else {
            next_custom = Some(normalize_custom_proxy_url(trimmed)?);
        }
    }

    let next_country = args
        .get("country")
        .and_then(Value::as_str)
        .map(normalize_country);
    let next_fallback = args.get("directFallback").and_then(Value::as_bool);

    {
        let mut s = write_state();
        let effective_mode = next_mode.unwrap_or(s.config.mode);
        let effective_custom = next_custom.as_deref().unwrap_or(&s.config.custom_url);
        if effective_mode == ProxyMode::Custom && effective_custom.is_empty() {
            return Err(Ns3Error::new(
                "custom proxy URL is required when mode is `custom`",
            ));
        }

        if let Some(mode) = next_mode {
            s.config.mode = mode;
        }
        if let Some(custom) = next_custom {
            s.config.custom_url = custom;
        }
        if let Some(country) = next_country {
            if country != s.config.country {
                // Country changed — drop stale pool so next refresh fetches matching nodes.
                s.config.country = country;
                s.pool.clear();
                s.active_proxy = None;
                s.cursor = 0;
                s.last_refreshed_instant = None;
                s.last_refresh_attempt = None;
                s.cooldown_until.clear();
            }
        }
        if let Some(fallback) = next_fallback {
            s.config.direct_fallback = fallback;
        }
        if s.config.mode == ProxyMode::Off {
            s.last_error = None;
        }
    }

    Ok(status())
}

pub fn status() -> Value {
    let s = read_state();
    let now = Instant::now();
    let available = s
        .pool
        .iter()
        .filter(|p| {
            s.cooldown_until
                .get(&p.url)
                .is_none_or(|until| *until <= now)
        })
        .count();
    let preview: Vec<Value> = s
        .pool
        .iter()
        .take(10)
        .map(|p| {
            json!({
                "url": p.url,
                "scheme": p.scheme,
                "host": p.host,
                "port": p.port,
                "source": p.source,
                "country": p.country,
                "anonymity": p.anonymity,
                "supportsHttps": p.supports_https,
                "latencyMs": p.latency_ms,
                "coolingDown": s.cooldown_until.get(&p.url).is_some_and(|until| *until > now),
            })
        })
        .collect();

    json!({
        "mode": s.config.mode.as_str(),
        "customUrl": redact_proxy_url(&s.config.custom_url),
        "country": s.config.country,
        "directFallback": s.config.direct_fallback,
        "socksSupported": true,
        "poolSize": s.pool.len(),
        "availableCount": available,
        "rawCandidateCount": s.raw_candidate_count,
        "testedCount": s.tested_count,
        "activeProxy": s.active_proxy.as_ref().map(|p| json!({
            "url": p.url,
            "scheme": p.scheme,
            "host": p.host,
            "port": p.port,
            "source": p.source,
            "country": p.country,
            "anonymity": p.anonymity,
            "latencyMs": p.latency_ms,
        })),
        "lastRefreshedAt": s.last_refreshed_at,
        "lastError": s.last_error,
        "sources": s.sources,
        "proxies": preview,
    })
}

/// Scrape freeproxy sources, verify HTTPS connectivity concurrently, and update pool.
pub fn refresh_pool(
    country_override: Option<&str>,
    max_candidates: Option<usize>,
) -> Result<Value> {
    refresh_pool_inner(country_override, max_candidates, false)
}

fn refresh_pool_inner(
    country_override: Option<&str>,
    max_candidates: Option<usize>,
    only_if_stale: bool,
) -> Result<Value> {
    let _guard = refresh_lock().lock().unwrap_or_else(|e| e.into_inner());

    if only_if_stale {
        let s = read_state();
        if s.config.mode != ProxyMode::Free {
            return Ok(status());
        }
        let stale = s.pool.is_empty()
            || s.last_refreshed_instant
                .is_none_or(|t| t.elapsed() >= POOL_TTL);
        let cooled = s
            .last_refresh_attempt
            .is_none_or(|t| t.elapsed() >= FAILED_REFRESH_COOLDOWN);
        if !stale || !cooled {
            return Ok(status());
        }
    }

    let country = match country_override {
        Some(raw) => {
            let norm = normalize_country(raw);
            write_state().config.country = norm.clone();
            norm
        }
        None => read_state().config.country.clone(),
    };
    let limit = max_candidates
        .unwrap_or(DEFAULT_MAX_CANDIDATES)
        .clamp(5, 60);

    {
        let mut s = write_state();
        s.last_refresh_attempt = Some(Instant::now());
    }

    let (raw_candidates, sources) = fetch_all_sources(&country);
    let raw_count = raw_candidates.len();
    let ranked = select_candidates(raw_candidates, &country, limit);
    let tested_count = ranked.len();
    let verified = probe_candidates(ranked);

    {
        let mut s = write_state();
        if s.config.country != country {
            return Ok(status());
        }
        s.raw_candidate_count = raw_count;
        s.tested_count = tested_count;
        s.sources = sources;
        s.cooldown_until.clear();
        s.cursor = 0;
        if verified.is_empty() {
            s.last_error = Some(if !country.is_empty() {
                format!(
                    "No working {country} proxies found right now. Try Any country or refresh again."
                )
            } else {
                "No working free proxies responded during verification.".to_string()
            });
            // Keep existing pool if we had one, otherwise empty.
        } else {
            s.active_proxy = verified.first().cloned();
            s.pool = verified;
            s.last_refreshed_at = Some(chrono::Utc::now().to_rfc3339());
            s.last_refreshed_instant = Some(Instant::now());
            s.last_error = None;
        }
    }

    Ok(status())
}

/// Probe a specific custom proxy URL (or the current active proxy) against `PROBE_URL`.
pub fn test_proxy(raw_url: Option<&str>) -> Result<Value> {
    let target = match raw_url.map(str::trim).filter(|s| !s.is_empty()) {
        Some(url) => normalize_custom_proxy_url(url)?,
        None => {
            let s = read_state();
            match s.config.mode {
                ProxyMode::Custom => {
                    if s.config.custom_url.is_empty() {
                        return Err(Ns3Error::new("No custom proxy URL configured"));
                    }
                    s.config.custom_url.clone()
                }
                ProxyMode::Free => s
                    .active_proxy
                    .as_ref()
                    .or_else(|| s.pool.first())
                    .map(|p| p.url.clone())
                    .ok_or_else(|| {
                        Ns3Error::new("No free proxy loaded yet — refresh the pool first")
                    })?,
                ProxyMode::Off => {
                    return Err(Ns3Error::new("Proxy is currently turned off"));
                }
            }
        }
    };

    let redacted = redact_proxy_url(&target);
    match probe_one(&target) {
        Ok(latency_ms) => Ok(json!({
            "ok": true,
            "proxy": redacted,
            "latencyMs": latency_ms,
        })),
        Err(error) => Ok(json!({
            "ok": false,
            "proxy": redacted,
            "error": error.to_string(),
        })),
    }
}

/* -------------------------------------------------------------------------- */
/* Request routing helpers called by `natives::http_request`                  */
/* -------------------------------------------------------------------------- */

pub struct RoutingSnapshot {
    pub mode: ProxyMode,
    pub custom_url: String,
    pub direct_fallback: bool,
    pub free_candidates: Vec<ProxyCandidate>,
}

/// Snapshot routing decision for one extension `fetch()` request.
/// Automatically refreshes the free pool once if empty/stale (with cooldown).
pub fn prepare_routing() -> RoutingSnapshot {
    let needs_refresh = {
        let s = read_state();
        if s.config.mode != ProxyMode::Free {
            false
        } else {
            let stale = s.pool.is_empty()
                || s.last_refreshed_instant
                    .is_none_or(|t| t.elapsed() >= POOL_TTL);
            let cooled = s
                .last_refresh_attempt
                .is_none_or(|t| t.elapsed() >= FAILED_REFRESH_COOLDOWN);
            stale && cooled
        }
    };

    if needs_refresh {
        let _ = refresh_pool_inner(None, None, true);
    }

    let mut s = write_state();
    let now = Instant::now();
    s.cooldown_until.retain(|_, until| *until > now);

    let mut free_candidates = Vec::new();
    if s.config.mode == ProxyMode::Free && !s.pool.is_empty() {
        let len = s.pool.len();
        let start = s.cursor % len;
        let mut picked = 0usize;
        for offset in 0..len {
            let idx = (start + offset) % len;
            let cand = &s.pool[idx];
            if s.cooldown_until.contains_key(&cand.url) {
                continue;
            }
            free_candidates.push(cand.clone());
            picked += 1;
            if picked >= 2 {
                s.cursor = (idx + 1) % len;
                break;
            }
        }
        // If everything is cooling down, fall back to the fastest known entry once.
        if free_candidates.is_empty() {
            free_candidates.push(s.pool[0].clone());
        }
    }

    RoutingSnapshot {
        mode: s.config.mode,
        custom_url: s.config.custom_url.clone(),
        direct_fallback: s.config.direct_fallback,
        free_candidates,
    }
}

pub fn mark_proxy_failed(proxy_url: &str, error: &str) {
    let mut s = write_state();
    s.cooldown_until
        .insert(proxy_url.to_string(), Instant::now() + BAD_PROXY_COOLDOWN);
    let safe_err = error.replace(proxy_url, &redact_proxy_url(proxy_url));
    s.last_error = Some(format!("{}: {}", redact_proxy_url(proxy_url), safe_err));
    if s.active_proxy.as_ref().is_some_and(|p| p.url == proxy_url) {
        s.active_proxy = None;
    }
}

pub fn mark_proxy_ok(candidate: &ProxyCandidate) {
    let mut s = write_state();
    s.cooldown_until.remove(&candidate.url);
    s.active_proxy = Some(candidate.clone());
    s.last_error = None;
}

/* -------------------------------------------------------------------------- */
/* FreeProxy source scraping (adapted from CharlesPikachu/freeproxy, Apache2) */
/* -------------------------------------------------------------------------- */

const MAX_LIST_BYTES: usize = 4 * 1024 * 1024;

fn read_bounded_text(resp: reqwest::blocking::Response, limit: usize) -> Result<String> {
    use std::io::Read;
    let mut buf = Vec::new();
    resp.take(limit as u64 + 1).read_to_end(&mut buf)?;
    if buf.len() > limit {
        return Err(Ns3Error::new("proxy list response exceeds size limit"));
    }
    Ok(String::from_utf8_lossy(&buf).into_owned())
}

fn read_bounded_json<T: serde::de::DeserializeOwned>(
    resp: reqwest::blocking::Response,
    limit: usize,
) -> Result<T> {
    let text = read_bounded_text(resp, limit)?;
    serde_json::from_str(&text).map_err(|e| Ns3Error::new(format!("invalid proxy JSON: {e}")))
}

fn build_direct_probe_client(timeout: Duration) -> Result<reqwest::blocking::Client> {
    let tls = tls_client_config()?;
    let redirect_policy = reqwest::redirect::Policy::custom(|attempt| {
        if attempt.previous().len() >= 5 {
            return attempt.error("too many redirects");
        }
        if attempt.url().scheme() != "https" {
            return attempt.error("non-https redirect refused");
        }
        attempt.follow()
    });
    Ok(reqwest::blocking::Client::builder()
        .connect_timeout(Duration::from_secs(5))
        .timeout(timeout)
        .redirect(redirect_policy)
        .tls_backend_preconfigured(tls)
        .user_agent("Mozilla/5.0 (Linux; Android 14) ns3/1.0")
        .build()?)
}

fn fetch_all_sources(country_filter: &str) -> (Vec<ProxyCandidate>, Vec<SourceFetchStat>) {
    let Ok(client) = build_direct_probe_client(SOURCE_TIMEOUT) else {
        return (
            Vec::new(),
            vec![SourceFetchStat {
                name: "tls".to_string(),
                fetched: 0,
                error: Some("TLS init failed".to_string()),
            }],
        );
    };

    let cf = country_filter.to_string();
    thread::scope(|scope| {
        let h_scrape = scope.spawn(|| fetch_proxyscrape(&client));
        let h_fly = scope.spawn(|| fetch_proxifly(&client));
        let h_geo = scope.spawn(|| fetch_geonode(&client));
        let h_open = scope.spawn(|| fetch_openproxylist(&client));
        let h_speed = scope.spawn(|| fetch_thespeedx(&client));

        let mut all = Vec::new();
        let mut stats = Vec::new();
        for (name, res) in [
            (
                "proxyscrape",
                h_scrape
                    .join()
                    .unwrap_or_else(|_| Err(Ns3Error::new("panic"))),
            ),
            (
                "proxifly",
                h_fly.join().unwrap_or_else(|_| Err(Ns3Error::new("panic"))),
            ),
            (
                "geonode",
                h_geo.join().unwrap_or_else(|_| Err(Ns3Error::new("panic"))),
            ),
            (
                "openproxylist",
                h_open
                    .join()
                    .unwrap_or_else(|_| Err(Ns3Error::new("panic"))),
            ),
            (
                "thespeedx",
                h_speed
                    .join()
                    .unwrap_or_else(|_| Err(Ns3Error::new("panic"))),
            ),
        ] {
            match res {
                Ok(mut items) => {
                    stats.push(SourceFetchStat {
                        name: name.to_string(),
                        fetched: items.len(),
                        error: None,
                    });
                    all.append(&mut items);
                }
                Err(err) => {
                    stats.push(SourceFetchStat {
                        name: name.to_string(),
                        fetched: 0,
                        error: Some(err.to_string()),
                    });
                }
            }
        }
        let _ = cf;
        (all, stats)
    })
}

fn fetch_proxyscrape(client: &reqwest::blocking::Client) -> Result<Vec<ProxyCandidate>> {
    let url = "https://api.proxyscrape.com/v4/free-proxy-list/get?request=get_proxies&proxy_format=protocolipport&format=json&limit=200";
    let resp = client.get(url).send()?.error_for_status()?;
    let body: Value = read_bounded_json(resp, MAX_LIST_BYTES)?;
    let mut out = Vec::new();
    let Some(items) = body.get("proxies").and_then(Value::as_array) else {
        return Ok(out);
    };
    for item in items {
        if item.get("alive").and_then(Value::as_bool) == Some(false) {
            continue;
        }
        let scheme = item
            .get("protocol")
            .and_then(Value::as_str)
            .unwrap_or("http");
        let ip = item.get("ip").and_then(Value::as_str).unwrap_or("");
        let port = item.get("port").and_then(Value::as_u64).unwrap_or(0);
        let country = item
            .pointer("/ip_data/countryCode")
            .and_then(Value::as_str)
            .unwrap_or("");
        let anonymity = item.get("anonymity").and_then(Value::as_str).unwrap_or("");
        let latency = item
            .get("average_timeout")
            .or_else(|| item.get("timeout"))
            .and_then(Value::as_f64)
            .filter(|v| *v > 0.0)
            .map(|v| v.round() as u64);
        let supports_https = item
            .get("ssl")
            .and_then(Value::as_bool)
            .unwrap_or(matches!(scheme, "https" | "socks5" | "socks5h"));
        if let Some(c) = make_candidate(
            scheme,
            ip,
            port,
            "proxyscrape",
            country,
            anonymity,
            supports_https,
            latency,
        ) {
            out.push(c);
        }
    }
    Ok(out)
}

fn fetch_proxifly(client: &reqwest::blocking::Client) -> Result<Vec<ProxyCandidate>> {
    let mut out = Vec::new();
    let mut last_err = None;
    for url in [
        "https://cdn.jsdelivr.net/gh/proxifly/free-proxy-list@main/proxies/protocols/https/data.json",
        "https://cdn.jsdelivr.net/gh/proxifly/free-proxy-list@main/proxies/protocols/socks5/data.json",
        "https://cdn.jsdelivr.net/gh/proxifly/free-proxy-list@main/proxies/protocols/http/data.json",
    ] {
        match client.get(url).send().and_then(|r| r.error_for_status()) {
            Ok(resp) => {
                if let Ok(items) = read_bounded_json::<Vec<Value>>(resp, MAX_LIST_BYTES) {
                    for item in items.into_iter().take(150) {
                        let scheme = item
                            .get("protocol")
                            .and_then(Value::as_str)
                            .unwrap_or("http");
                        let ip = item.get("ip").and_then(Value::as_str).unwrap_or("");
                        let port = item.get("port").and_then(Value::as_u64).unwrap_or(0);
                        let country = item
                            .pointer("/geolocation/country")
                            .and_then(Value::as_str)
                            .unwrap_or("");
                        let anonymity = item.get("anonymity").and_then(Value::as_str).unwrap_or("");
                        let https = item
                            .get("https")
                            .and_then(Value::as_bool)
                            .unwrap_or(matches!(scheme, "https" | "socks5" | "socks5h"));
                        if let Some(c) = make_candidate(
                            scheme, ip, port, "proxifly", country, anonymity, https, None,
                        ) {
                            out.push(c);
                        }
                    }
                }
            }
            Err(err) => last_err = Some(Ns3Error::from(err)),
        }
    }
    if out.is_empty() {
        if let Some(err) = last_err {
            return Err(err);
        }
    }
    Ok(out)
}

fn fetch_geonode(client: &reqwest::blocking::Client) -> Result<Vec<ProxyCandidate>> {
    let url = "https://proxylist.geonode.com/api/proxy-list?limit=150&page=1&sort_by=lastChecked&sort_type=desc";
    let resp = client.get(url).send()?.error_for_status()?;
    let body: Value = read_bounded_json(resp, MAX_LIST_BYTES)?;
    let mut out = Vec::new();
    let Some(items) = body.get("data").and_then(Value::as_array) else {
        return Ok(out);
    };
    for item in items {
        let schemes: Vec<&str> = item
            .get("protocols")
            .and_then(Value::as_array)
            .map(|arr| arr.iter().filter_map(Value::as_str).collect())
            .unwrap_or_default();
        let scheme = schemes
            .iter()
            .copied()
            .find(|s| matches!(*s, "socks5" | "https"))
            .or_else(|| schemes.first().copied())
            .unwrap_or("http");
        let ip = item.get("ip").and_then(Value::as_str).unwrap_or("");
        let port = item
            .get("port")
            .and_then(|v| {
                v.as_u64()
                    .or_else(|| v.as_str().and_then(|s| s.parse::<u64>().ok()))
            })
            .unwrap_or(0);
        let country = item.get("country").and_then(Value::as_str).unwrap_or("");
        let anonymity = item
            .get("anonymityLevel")
            .and_then(Value::as_str)
            .unwrap_or("");
        let latency = item
            .get("latency")
            .or_else(|| item.get("responseTime"))
            .and_then(Value::as_f64)
            .filter(|v| *v > 0.0)
            .map(|v| v.round() as u64);
        let supports_https = matches!(scheme, "https" | "socks5" | "socks5h");
        if let Some(c) = make_candidate(
            scheme,
            ip,
            port,
            "geonode",
            country,
            anonymity,
            supports_https,
            latency,
        ) {
            out.push(c);
        }
    }
    Ok(out)
}

fn fetch_openproxylist(client: &reqwest::blocking::Client) -> Result<Vec<ProxyCandidate>> {
    fetch_plain_lists(
        client,
        "openproxylist",
        &[
            ("https", "https://api.openproxylist.xyz/https.txt", true),
            ("socks5", "https://api.openproxylist.xyz/socks5.txt", true),
            ("http", "https://api.openproxylist.xyz/http.txt", false),
        ],
    )
}

fn fetch_thespeedx(client: &reqwest::blocking::Client) -> Result<Vec<ProxyCandidate>> {
    fetch_plain_lists(
        client,
        "thespeedx",
        &[
            (
                "socks5",
                "https://raw.githubusercontent.com/TheSpeedX/SOCKS-List/master/socks5.txt",
                true,
            ),
            (
                "http",
                "https://raw.githubusercontent.com/TheSpeedX/SOCKS-List/master/http.txt",
                false,
            ),
        ],
    )
}

fn fetch_plain_lists(
    client: &reqwest::blocking::Client,
    source: &str,
    lists: &[(&str, &str, bool)],
) -> Result<Vec<ProxyCandidate>> {
    let mut out = Vec::new();
    let mut last_err = None;
    for (scheme, url, supports_https) in lists {
        match client.get(*url).send().and_then(|r| r.error_for_status()) {
            Ok(resp) => {
                if let Ok(text) = read_bounded_text(resp, MAX_LIST_BYTES) {
                    let mut count = 0usize;
                    for line in text.lines() {
                        if count >= 120 {
                            break;
                        }
                        if let Some((ip, port)) = parse_host_port(line) {
                            if let Some(c) = make_candidate(
                                scheme,
                                ip,
                                port as u64,
                                source,
                                "",
                                "",
                                *supports_https,
                                None,
                            ) {
                                out.push(c);
                                count += 1;
                            }
                        }
                    }
                }
            }
            Err(err) => last_err = Some(Ns3Error::from(err)),
        }
    }
    if out.is_empty() {
        if let Some(err) = last_err {
            return Err(err);
        }
    }
    Ok(out)
}

/* -------------------------------------------------------------------------- */
/* Verification                                                               */
/* -------------------------------------------------------------------------- */

fn probe_candidates(candidates: Vec<ProxyCandidate>) -> Vec<ProxyCandidate> {
    if candidates.is_empty() {
        return Vec::new();
    }
    let queue = Mutex::new(candidates);
    let results = Mutex::new(Vec::<ProxyCandidate>::new());
    let workers = PROBE_CONCURRENCY;

    thread::scope(|scope| {
        for _ in 0..workers {
            scope.spawn(|| {
                loop {
                    let next = {
                        let mut q = queue.lock().unwrap_or_else(|e| e.into_inner());
                        q.pop()
                    };
                    let Some(mut cand) = next else { break };
                    if let Ok(latency) = probe_one(&cand.url) {
                        cand.latency_ms = Some(latency);
                        let mut r = results.lock().unwrap_or_else(|e| e.into_inner());
                        r.push(cand);
                    }
                }
            });
        }
    });

    let mut verified = results.into_inner().unwrap_or_else(|e| e.into_inner());
    verified.sort_by_key(|p| p.latency_ms.unwrap_or(u64::MAX));
    verified.truncate(MAX_VERIFIED_POOL);
    verified
}

fn probe_one(proxy_url: &str) -> Result<u64> {
    let proxy = reqwest::Proxy::all(proxy_url)
        .map_err(|e| Ns3Error::new(format!("invalid proxy URL: {e}")))?;
    let tls = tls_client_config()?;
    let client = reqwest::blocking::Client::builder()
        .proxy(proxy)
        .connect_timeout(PROBE_CONNECT_TIMEOUT)
        .timeout(PROBE_TIMEOUT)
        .redirect(reqwest::redirect::Policy::none())
        .tls_backend_preconfigured(tls)
        .build()?;
    let start = Instant::now();
    let resp = client.get(PROBE_URL).send()?;
    let status = resp.status().as_u16();
    if status == 204 || (200..300).contains(&status) {
        Ok(start.elapsed().as_millis() as u64)
    } else {
        Err(Ns3Error::new(format!("probe returned HTTP {status}")))
    }
}

/* -------------------------------------------------------------------------- */
/* Candidate parsing, filtering, normalization & redaction                    */
/* -------------------------------------------------------------------------- */

#[allow(clippy::too_many_arguments)]
fn make_candidate(
    raw_scheme: &str,
    raw_ip: &str,
    raw_port: u64,
    source: &str,
    country: &str,
    anonymity: &str,
    supports_https: bool,
    latency_ms: Option<u64>,
) -> Option<ProxyCandidate> {
    let scheme = match raw_scheme.trim().to_ascii_lowercase().as_str() {
        "http" => "http",
        "https" => "https",
        "socks5" => "socks5",
        "socks5h" => "socks5h",
        "socks4" => "socks4",
        _ => return None,
    };
    let ip = parse_public_ip(raw_ip.trim())?;
    if raw_port == 0 || raw_port > u16::MAX as u64 {
        return None;
    }
    let port = raw_port as u16;
    let host = ip.to_string();
    let url = format!("{scheme}://{host}:{port}");
    Some(ProxyCandidate {
        url,
        scheme: scheme.to_string(),
        host,
        port,
        source: source.to_string(),
        country: normalize_country(country),
        anonymity: anonymity.trim().to_ascii_lowercase(),
        supports_https,
        latency_ms,
    })
}

fn select_candidates(
    raw: Vec<ProxyCandidate>,
    country_filter: &str,
    limit: usize,
) -> Vec<ProxyCandidate> {
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for item in raw {
        if !country_filter.is_empty() && item.country != country_filter {
            continue;
        }
        if seen.insert(item.url.clone()) {
            out.push(item);
        }
    }

    // Score ascending: lower is better.
    out.sort_by_key(|p| {
        let https_rank = if p.supports_https { 0u8 } else { 1u8 };
        let anon_rank = match p.anonymity.as_str() {
            "elite" | "high" | "high_anonymous" => 0u8,
            "anonymous" => 1u8,
            "" => 2u8,
            _ => 3u8,
        };
        let scheme_rank = match p.scheme.as_str() {
            "https" | "socks5" | "socks5h" => 0u8,
            "http" => 1u8,
            _ => 2u8,
        };
        let lat = p.latency_ms.unwrap_or(5_000);
        (https_rank, anon_rank, scheme_rank, lat)
    });
    out.truncate(limit);
    // Reverse so `.pop()` in worker threads takes the highest-ranked entries first.
    out.reverse();
    out
}

pub fn parse_host_port(raw: &str) -> Option<(&str, u16)> {
    let line = raw.trim();
    if line.is_empty() || line.starts_with('#') {
        return None;
    }
    let (host, port_str) = line.rsplit_once(':')?;
    let port = port_str.trim().parse::<u16>().ok()?;
    if port == 0 {
        return None;
    }
    Some((host.trim(), port))
}

pub fn parse_public_ip(raw: &str) -> Option<IpAddr> {
    let addr: IpAddr = raw.parse().ok()?;
    match addr {
        IpAddr::V4(v4) if is_public_ipv4(v4) => Some(IpAddr::V4(v4)),
        _ => None,
    }
}

fn is_public_ipv4(ip: Ipv4Addr) -> bool {
    let o = ip.octets();
    if ip.is_private()
        || ip.is_loopback()
        || ip.is_link_local()
        || ip.is_broadcast()
        || ip.is_documentation()
        || ip.is_multicast()
        || ip.is_unspecified()
    {
        return false;
    }
    // RFC 6598 CGNAT (100.64.0.0/10) and reserved (240.0.0.0/4)
    if (o[0] == 100 && (64..=127).contains(&o[1])) || o[0] >= 240 || o[0] == 0 {
        return false;
    }
    true
}

pub fn normalize_country(raw: &str) -> String {
    let cleaned = raw.trim().to_ascii_uppercase();
    if cleaned.len() == 2 && cleaned.bytes().all(|b| b.is_ascii_alphabetic()) {
        cleaned
    } else {
        String::new()
    }
}

pub fn normalize_custom_proxy_url(raw: &str) -> Result<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(Ns3Error::new("proxy URL cannot be empty"));
    }
    if trimmed.chars().any(char::is_control) || trimmed.chars().any(char::is_whitespace) {
        return Err(Ns3Error::new("proxy URL contains invalid whitespace"));
    }
    let with_scheme = if trimmed.contains("://") {
        trimmed.to_string()
    } else {
        format!("http://{trimmed}")
    };
    let parsed =
        Url::parse(&with_scheme).map_err(|e| Ns3Error::new(format!("invalid proxy URL: {e}")))?;
    match parsed.scheme() {
        "http" | "https" | "socks4" | "socks4a" | "socks5" | "socks5h" => {}
        other => {
            return Err(Ns3Error::new(format!(
                "unsupported proxy scheme `{other}` (use http, https, socks5, or socks4)"
            )));
        }
    }
    if parsed.host_str().is_none_or(str::is_empty) {
        return Err(Ns3Error::new("proxy URL must include a host"));
    }
    if parsed.port_or_known_default().is_none() {
        return Err(Ns3Error::new("proxy URL must include a port"));
    }
    Ok(parsed.to_string().trim_end_matches('/').to_string())
}

pub fn redact_proxy_url(raw: &str) -> String {
    if raw.is_empty() {
        return String::new();
    }
    let Ok(mut parsed) = Url::parse(raw) else {
        return "<invalid-proxy-url>".to_string();
    };
    if !parsed.username().is_empty() || parsed.password().is_some() {
        let _ = parsed.set_username("***");
        let _ = parsed.set_password(None);
    }
    parsed.to_string().trim_end_matches('/').to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_private_and_loopback_ips() {
        assert!(parse_public_ip("127.0.0.1").is_none());
        assert!(parse_public_ip("10.0.0.5").is_none());
        assert!(parse_public_ip("192.168.1.10").is_none());
        assert!(parse_public_ip("172.16.0.1").is_none());
        assert!(parse_public_ip("169.254.1.1").is_none());
        assert!(parse_public_ip("100.64.0.1").is_none());
        assert!(parse_public_ip("0.0.0.0").is_none());
        assert!(parse_public_ip("8.8.8.8").is_some());
    }

    #[test]
    fn normalizes_and_redacts_custom_proxy_urls() {
        assert_eq!(
            normalize_custom_proxy_url("1.2.3.4:8080").unwrap(),
            "http://1.2.3.4:8080"
        );
        assert_eq!(
            normalize_custom_proxy_url("socks5://user:secret@1.2.3.4:1080").unwrap(),
            "socks5://user:secret@1.2.3.4:1080"
        );
        assert_eq!(
            redact_proxy_url("socks5://user:secret@1.2.3.4:1080"),
            "socks5://***@1.2.3.4:1080"
        );
        assert!(normalize_custom_proxy_url("ftp://1.2.3.4:21").is_err());
        assert!(normalize_custom_proxy_url("file:///etc/passwd").is_err());
        assert!(normalize_custom_proxy_url("http://bad host:8080").is_err());
    }

    #[test]
    fn ranks_https_elite_and_filters_country() {
        let raw = vec![
            make_candidate(
                "http",
                "1.1.1.1",
                80,
                "a",
                "US",
                "transparent",
                false,
                Some(100),
            )
            .unwrap(),
            make_candidate("https", "2.2.2.2", 443, "b", "US", "elite", true, Some(300)).unwrap(),
            make_candidate(
                "socks5",
                "3.3.3.3",
                1080,
                "c",
                "DE",
                "elite",
                true,
                Some(50),
            )
            .unwrap(),
            make_candidate(
                "https",
                "2.2.2.2",
                443,
                "dup",
                "US",
                "elite",
                true,
                Some(10),
            )
            .unwrap(),
        ];
        let us = select_candidates(raw, "US", 10);
        assert_eq!(us.len(), 2);
        // Reversed for .pop(): highest-ranked element sits at the end.
        assert_eq!(us.last().unwrap().host, "2.2.2.2");
    }

    #[test]
    fn parses_plain_host_port_lines() {
        assert_eq!(
            parse_host_port(" 8.8.4.4:8080 \r\n"),
            Some(("8.8.4.4", 8080))
        );
        assert_eq!(parse_host_port("# comment"), None);
        assert_eq!(parse_host_port("8.8.4.4:0"), None);
        assert_eq!(parse_host_port("not-a-proxy"), None);
    }

    #[test]
    fn configure_validates_and_defaults_off() {
        let st = status();
        assert_eq!(st["mode"], "off");
        assert!(configure(&json!({ "mode": "custom", "customUrl": "" })).is_err());
        assert!(configure(&json!({ "mode": "banana" })).is_err());
    }
}
