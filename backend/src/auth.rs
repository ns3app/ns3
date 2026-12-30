use std::{
    hash::{BuildHasher, Hash, Hasher},
    io::Read,
    time::{SystemTime, UNIX_EPOCH},
};

use base64::{Engine as _, engine::general_purpose::STANDARD as B64};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

use crate::{
    env::{Env, lock},
    error::{Ns3Error, Result},
};

/// Handle the `auth.*` API used by the extension prelude.
pub fn auth_op(env: &Env, op: &str, args_json: &str) -> Result<String> {
    let args: Value = serde_json::from_str(args_json).unwrap_or_else(|_| json!([]));
    let list = args.as_array().cloned().unwrap_or_default();

    match op {
        "openUrl" => {
            let url = list.first().and_then(Value::as_str).unwrap_or("");
            let callback = list.get(1).and_then(Value::as_str).unwrap_or("");
            {
                let mut state = lock(&env.auth);
                state.insert("auth_url".to_string(), json!(url));
                state.insert("callback_url".to_string(), json!(callback));
            }
            let _ = env.save_auth();
            Ok(json!({ "success": true }).to_string())
        }
        "getCode" => {
            let state = lock(&env.auth);
            let code = state.get("code").and_then(Value::as_str).unwrap_or("");
            Ok(json!({ "code": code }).to_string())
        }
        "setCode" => {
            let value = list.first().cloned().unwrap_or_else(|| json!({}));
            merge_auth(env, &value);
            Ok(json!({ "success": true }).to_string())
        }
        "isAuthenticated" => {
            let state = lock(&env.auth);
            let has_token = has_access_token(&state);
            Ok(json!({ "value": has_token }).to_string())
        }
        "getTokens" => {
            let state = lock(&env.auth);
            let expires_at = state.get("expires_at").and_then(Value::as_i64).unwrap_or(0);
            let expired = expires_at > 0 && now_secs() > expires_at;
            Ok(json!({
                "access_token": state.get("access_token").cloned().unwrap_or(Value::Null),
                "refresh_token": state.get("refresh_token").cloned().unwrap_or(Value::Null),
                "is_authenticated": has_access_token(&state),
                "expires_at": expires_at,
                "is_expired": expired,
            })
            .to_string())
        }
        "clear" => {
            lock(&env.auth).clear();
            lock(&env.pkce).clear();
            let _ = env.save_auth();
            Ok(json!({ "success": true }).to_string())
        }
        "generatePKCE" => {
            let length = list
                .first()
                .and_then(Value::as_u64)
                .unwrap_or(64)
                .clamp(43, 128) as usize;
            let verifier = pkce_verifier(length);
            let challenge = b64url(&Sha256::digest(verifier.as_bytes()));
            {
                let mut pkce = lock(&env.pkce);
                pkce.insert("verifier".to_string(), json!(verifier));
                pkce.insert("challenge".to_string(), json!(challenge));
                pkce.insert("method".to_string(), json!("S256"));
            }
            Ok(json!({
                "verifier": verifier,
                "challenge": challenge,
                "method": "S256"
            })
            .to_string())
        }
        "getPKCE" => {
            let pkce = lock(&env.pkce);
            Ok(Value::Object(pkce.clone()).to_string())
        }
        "startOAuth" => {
            let config = list.first().cloned().unwrap_or_else(|| json!({}));
            let auth_url = config.get("authUrl").and_then(Value::as_str).unwrap_or("");
            let client_id = config.get("clientId").and_then(Value::as_str).unwrap_or("");
            let redirect = config
                .get("redirectUri")
                .and_then(Value::as_str)
                .unwrap_or("");
            let scope = config.get("scope").and_then(Value::as_str).unwrap_or("");
            if auth_url.is_empty() || client_id.is_empty() {
                return Err(Ns3Error::new("authUrl and clientId are required"));
            }
            let parsed_auth = reqwest::Url::parse(auth_url)
                .map_err(|error| Ns3Error::new(format!("invalid authUrl: {error}")))?;
            if !matches!(parsed_auth.scheme(), "http" | "https") {
                return Err(Ns3Error::new(format!(
                    "unsupported authUrl scheme `{}`",
                    parsed_auth.scheme()
                )));
            }

            let verifier = pkce_verifier(64);
            let challenge = b64url(&Sha256::digest(verifier.as_bytes()));
            {
                let mut pkce = lock(&env.pkce);
                pkce.insert("verifier".to_string(), json!(verifier));
                pkce.insert("challenge".to_string(), json!(challenge));
                pkce.insert("method".to_string(), json!("S256"));
            }

            let sep = if auth_url.contains('?') { '&' } else { '?' };
            let mut url = format!(
                "{auth_url}{sep}client_id={}&response_type=code&redirect_uri={}&code_challenge={}&code_challenge_method=S256",
                percent_encode(client_id),
                percent_encode(redirect),
                challenge
            );
            if !scope.is_empty() {
                url.push_str("&scope=");
                url.push_str(&percent_encode(scope));
            }
            if let Some(extra) = config.get("extraParams").and_then(Value::as_object) {
                for (key, value) in extra {
                    url.push('&');
                    url.push_str(&percent_encode(key));
                    url.push('=');
                    url.push_str(&percent_encode(&value_to_string(value)));
                }
            }

            {
                let mut state = lock(&env.auth);
                state.insert("auth_url".to_string(), json!(url));
                state.insert("callback_url".to_string(), json!(redirect));
            }
            let _ = env.save_auth();
            Ok(json!({ "success": true, "authUrl": url }).to_string())
        }
        "exchangeCode" => {
            let config = list.first().cloned().unwrap_or_else(|| json!({}));
            let token_url = config.get("tokenUrl").and_then(Value::as_str).unwrap_or("");
            if token_url.is_empty() {
                return Err(Ns3Error::new("tokenUrl is required"));
            }
            crate::natives::check_domain(env, token_url)?;
            let client_id = config.get("clientId").and_then(Value::as_str).unwrap_or("");
            let code = config.get("code").and_then(Value::as_str).unwrap_or("");
            let redirect = config
                .get("redirectUri")
                .and_then(Value::as_str)
                .unwrap_or("");

            let verifier = {
                let pkce = lock(&env.pkce);
                pkce.get("verifier")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string()
            };

            let mut form: Vec<(String, String)> = vec![
                ("grant_type".to_string(), "authorization_code".to_string()),
                ("client_id".to_string(), client_id.to_string()),
                ("code".to_string(), code.to_string()),
            ];
            if !redirect.is_empty() {
                form.push(("redirect_uri".to_string(), redirect.to_string()));
            }
            if !verifier.is_empty() {
                form.push(("code_verifier".to_string(), verifier));
            }
            if let Some(extra) = config.get("extraParams").and_then(Value::as_object) {
                for (key, value) in extra {
                    form.push((key.clone(), value_to_string(value)));
                }
            }

            let body = form
                .iter()
                .map(|(key, value)| format!("{}={}", percent_encode(key), percent_encode(value)))
                .collect::<Vec<_>>()
                .join("&");

            let headers = vec![(
                "Content-Type".to_string(),
                "application/x-www-form-urlencoded".to_string(),
            )];
            let response = crate::natives::send_with_proxy(
                env,
                &reqwest::Method::POST,
                token_url,
                &headers,
                Some(&body),
            )
            .map_err(|error| Ns3Error::new(format!("token request failed: {error}")))?;
            crate::natives::validate_redirect_response(env, token_url, &response)?;
            let status = response.status();
            const MAX_TOKEN_BODY: usize = 1024 * 1024;
            let mut raw = Vec::new();
            response
                .take(MAX_TOKEN_BODY as u64 + 1)
                .read_to_end(&mut raw)
                .map_err(|error| Ns3Error::new(format!("token response failed: {error}")))?;
            if raw.len() > MAX_TOKEN_BODY {
                return Err(Ns3Error::new("token response exceeds size limit"));
            }
            let text = String::from_utf8_lossy(&raw).into_owned();

            if !status.is_success() {
                return Ok(json!({
                    "success": false,
                    "error": format!("HTTP {}: {}", status.as_u16(), text)
                })
                .to_string());
            }

            let tokens: Value = serde_json::from_str(&text).unwrap_or_else(|_| json!({}));
            merge_auth(env, &tokens);
            Ok(json!({
                "success": true,
                "access_token": tokens.get("access_token").cloned().unwrap_or(Value::Null),
                "refresh_token": tokens.get("refresh_token").cloned().unwrap_or(Value::Null)
            })
            .to_string())
        }
        _ => Ok(json!({ "error": format!("unknown auth operation: {op}") }).to_string()),
    }
}

fn has_access_token(state: &serde_json::Map<String, Value>) -> bool {
    match state.get("access_token") {
        Some(Value::String(s)) => !s.trim().is_empty(),
        Some(Value::Null) | None => false,
        Some(_) => true,
    }
}

fn merge_auth(env: &Env, value: &Value) {
    {
        let mut state = lock(&env.auth);
        if let Some(object) = value.as_object() {
            for (key, entry) in object {
                state.insert(key.clone(), entry.clone());
            }
        }
        if let Some(expires_in) = value.get("expires_in").and_then(Value::as_i64) {
            state.insert(
                "expires_at".to_string(),
                json!(now_secs().saturating_add(expires_in)),
            );
        }
    }
    let _ = env.save_auth();
}

fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_secs() as i64)
        .unwrap_or(0)
}

fn pkce_verifier(length: usize) -> String {
    const CHARSET: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~";
    random_bytes(length)
        .iter()
        .map(|byte| CHARSET[(*byte as usize) % CHARSET.len()] as char)
        .collect()
}

fn random_bytes(length: usize) -> Vec<u8> {
    let mut out = Vec::with_capacity(length);
    let mut counter: u64 = 0;
    while out.len() < length {
        let mut hasher = std::collections::hash_map::RandomState::new().build_hasher();
        counter.hash(&mut hasher);
        out.extend_from_slice(&hasher.finish().to_le_bytes());
        counter = counter.wrapping_add(1);
    }
    out.truncate(length);
    out
}

fn b64url(bytes: &[u8]) -> String {
    B64.encode(bytes)
        .replace('+', "-")
        .replace('/', "_")
        .trim_end_matches('=')
        .to_string()
}

fn percent_encode(value: &str) -> String {
    let mut out = String::new();
    for byte in value.bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(byte as char)
            }
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

fn value_to_string(value: &Value) -> String {
    match value {
        Value::String(text) => text.clone(),
        other => other.to_string(),
    }
}
