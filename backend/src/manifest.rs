use std::collections::BTreeSet;
use std::fmt;

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::version::{host_supports_feature, parse_semver, validate_feature_syntax};

/// Provider capability types the ns3 host understands.
pub const PROVIDER_TYPES: &[&str] = &["metadata_provider", "download_provider", "lyrics_provider"];

/// Setting widget types a manifest may declare.
pub const SETTING_KINDS: &[&str] = &[
    "string", "text", "password", "number", "boolean", "select", "button",
];

/// Structural and compatibility errors for an extension manifest.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ManifestError {
    InvalidField {
        field: &'static str,
        message: String,
    },
    InvalidVersion {
        field: &'static str,
        value: String,
        message: String,
    },
    Duplicate {
        field: &'static str,
        value: String,
    },
    AppVersionTooOld {
        required: String,
        current: String,
    },
    UnsupportedFeature {
        feature: String,
        supported: Vec<String>,
    },
}

impl ManifestError {
    /// Stable machine-readable code for FFI/UI diagnostics.
    pub fn code(&self) -> &'static str {
        match self {
            Self::InvalidField { .. } => "invalid_field",
            Self::InvalidVersion { .. } => "invalid_version",
            Self::Duplicate { .. } => "duplicate",
            Self::AppVersionTooOld { .. } => "app_version_too_old",
            Self::UnsupportedFeature { .. } => "unsupported_feature",
        }
    }
}

impl fmt::Display for ManifestError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidField { field, message } => {
                write!(f, "invalid manifest field `{field}`: {message}")
            }
            Self::InvalidVersion {
                field,
                value,
                message,
            } => write!(
                f,
                "invalid semantic version in `{field}` ({value}): {message}"
            ),
            Self::Duplicate { field, value } => {
                write!(f, "duplicate value `{value}` in `{field}`")
            }
            Self::AppVersionTooOld { required, current } => write!(
                f,
                "extension requires app version >= {required} (current {current})"
            ),
            Self::UnsupportedFeature { feature, supported } => write!(
                f,
                "extension requires unsupported runtime feature `{feature}` (host supports: {})",
                supported.join(", ")
            ),
        }
    }
}

impl std::error::Error for ManifestError {}

/// Extension manifest. Unknown fields are kept in `extra` so manifests can
/// evolve without breaking older runtimes.
#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Manifest {
    pub name: String,
    #[serde(default)]
    pub display_name: String,
    #[serde(default)]
    pub version: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub author: String,
    #[serde(default)]
    pub homepage: String,
    #[serde(default)]
    pub icon: String,
    #[serde(default)]
    pub permissions: Permissions,
    #[serde(rename = "type", default)]
    pub types: Vec<String>,
    #[serde(default)]
    pub min_app_version: Option<String>,
    #[serde(default)]
    pub required_runtime_features: Vec<String>,
    #[serde(default)]
    pub skip_metadata_enrichment: bool,
    #[serde(default)]
    pub skip_builtin_fallback: bool,
    #[serde(default)]
    pub search_behavior: Option<SearchBehavior>,
    #[serde(default)]
    pub url_handler: Option<UrlHandler>,
    #[serde(default)]
    pub quality_options: Vec<QualityOption>,
    #[serde(default)]
    pub settings: Vec<SettingDef>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq)]
pub struct Permissions {
    #[serde(default)]
    pub network: Vec<String>,
    #[serde(default)]
    pub storage: bool,
    #[serde(default)]
    pub file: bool,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SearchBehavior {
    #[serde(default)]
    pub enabled: bool,
    #[serde(default)]
    pub placeholder: String,
    #[serde(default)]
    pub primary: bool,
    #[serde(default)]
    pub thumbnail_ratio: Option<String>,
    #[serde(default)]
    pub filters: Vec<Value>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

impl Default for SearchBehavior {
    fn default() -> Self {
        Self {
            enabled: false,
            placeholder: String::new(),
            primary: false,
            thumbnail_ratio: None,
            filters: Vec::new(),
            extra: Map::new(),
        }
    }
}

#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq)]
pub struct UrlHandler {
    #[serde(default)]
    pub enabled: bool,
    #[serde(default)]
    pub patterns: Vec<String>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct QualityOption {
    #[serde(default)]
    pub id: String,
    #[serde(default)]
    pub label: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub kind: Option<String>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SettingDef {
    #[serde(default)]
    pub key: String,
    #[serde(default)]
    pub label: String,
    #[serde(rename = "type", default)]
    pub kind: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default: Option<Value>,
    #[serde(default)]
    pub options: Vec<Value>,
    #[serde(default)]
    pub required: bool,
    #[serde(default)]
    pub secret: bool,
    #[serde(default)]
    pub description: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub action: Option<String>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

impl Manifest {
    /// Default user settings declared by the manifest, ready to pass to
    /// the extension's `initialize(config)`.
    pub fn settings_config(&self) -> Value {
        let mut map = Map::new();
        for setting in &self.settings {
            if setting.kind == "button" {
                continue;
            }
            if let Some(default) = &setting.default {
                map.insert(setting.key.clone(), default.clone());
            }
        }
        Value::Object(map)
    }

    /// Look up a declared setting by key.
    pub fn setting(&self, key: &str) -> Option<&SettingDef> {
        self.settings.iter().find(|setting| setting.key == key)
    }

    /// Keys whose values are secrets and must not be exposed to the UI.
    pub fn secret_keys(&self) -> BTreeSet<String> {
        self.settings
            .iter()
            .filter(|setting| setting.secret && setting.kind != "button")
            .map(|setting| setting.key.clone())
            .collect()
    }

    /// Structural validation that must pass before a package is installed.
    pub fn validate(&self) -> Result<(), ManifestError> {
        validate_name(&self.name)?;
        parse_semver("version", &self.version)?;

        if let Some(min_app_version) = &self.min_app_version {
            parse_semver("minAppVersion", min_app_version)?;
        }

        if self.types.is_empty() {
            return Err(invalid("type", "at least one provider type is required"));
        }
        let mut seen_types = BTreeSet::new();
        for provider_type in &self.types {
            if !PROVIDER_TYPES.contains(&provider_type.as_str()) {
                return Err(invalid(
                    "type",
                    format!("unsupported provider type `{provider_type}`"),
                ));
            }
            if !seen_types.insert(provider_type.clone()) {
                return Err(ManifestError::Duplicate {
                    field: "type",
                    value: provider_type.clone(),
                });
            }
        }

        let mut seen_features = BTreeSet::new();
        for feature in &self.required_runtime_features {
            validate_feature_syntax(feature)?;
            if !seen_features.insert(feature.clone()) {
                return Err(ManifestError::Duplicate {
                    field: "requiredRuntimeFeatures",
                    value: feature.clone(),
                });
            }
        }

        validate_network(&self.permissions.network)?;
        validate_url_handler(self.url_handler.as_ref())?;
        validate_quality_options(&self.quality_options)?;
        validate_settings(&self.settings)?;

        Ok(())
    }

    /// Check app-version and runtime-feature compatibility without making an
    /// install invalid. Loading can report this as an unsupported extension.
    pub fn ensure_compatible(
        &self,
        app_version: &str,
        supported_features: &[&str],
    ) -> Result<(), ManifestError> {
        let current = parse_semver("appVersion", app_version)?;

        for feature in &self.required_runtime_features {
            validate_feature_syntax(feature)?;
            if !host_supports_feature(feature, supported_features) {
                return Err(ManifestError::UnsupportedFeature {
                    feature: feature.clone(),
                    supported: supported_features
                        .iter()
                        .map(|value| (*value).to_string())
                        .collect(),
                });
            }
        }

        if let Some(min_app_version) = &self.min_app_version {
            let required = parse_semver("minAppVersion", min_app_version)?;
            if current < required {
                return Err(ManifestError::AppVersionTooOld {
                    required: min_app_version.clone(),
                    current: app_version.to_string(),
                });
            }
        }

        Ok(())
    }

    /// True when the manifest enables a given domain (wildcards allowed).
    pub fn allows_domain(&self, host: &str) -> bool {
        self.permissions.allows_domain(host)
    }
}

impl Permissions {
    /// True when `permissions.network` allows a given host (wildcards allowed).
    pub fn allows_domain(&self, host: &str) -> bool {
        let host = host.to_lowercase();
        if host.is_empty() {
            return false;
        }
        for pattern in &self.network {
            let pattern = pattern.to_lowercase();
            if pattern == host {
                return true;
            }
            if let Some(suffix) = pattern.strip_prefix("*.") {
                if host == suffix || host.ends_with(&format!(".{suffix}")) {
                    return true;
                }
            }
        }
        false
    }
}

fn invalid(field: &'static str, message: impl Into<String>) -> ManifestError {
    ManifestError::InvalidField {
        field,
        message: message.into(),
    }
}

fn validate_name(name: &str) -> Result<(), ManifestError> {
    if name.is_empty() {
        return Err(invalid("name", "name is required"));
    }
    if name.len() > 128 {
        return Err(invalid("name", "name is longer than 128 characters"));
    }
    let mut chars = name.chars();
    let Some(first) = chars.next() else {
        return Err(invalid("name", "name is required"));
    };
    if !first.is_ascii_lowercase() && !first.is_ascii_digit() {
        return Err(invalid(
            "name",
            "name must start with a lowercase letter or digit",
        ));
    }
    if !chars.all(|character| {
        character.is_ascii_lowercase()
            || character.is_ascii_digit()
            || matches!(character, '.' | '_' | '-')
    }) {
        return Err(invalid(
            "name",
            "name may only contain lowercase letters, digits, '.', '_' and '-'",
        ));
    }
    Ok(())
}

fn validate_network(patterns: &[String]) -> Result<(), ManifestError> {
    for pattern in patterns {
        let lower = pattern.to_ascii_lowercase();
        if lower.is_empty() {
            return Err(invalid("permissions.network", "domain pattern is empty"));
        }
        if lower == "*" {
            return Err(invalid(
                "permissions.network",
                "wildcard '*' is not allowed; list explicit domains",
            ));
        }
        if lower.contains("://")
            || lower.contains('/')
            || lower.contains('?')
            || lower.contains('#')
            || lower.chars().any(char::is_whitespace)
        {
            return Err(invalid(
                "permissions.network",
                format!("`{pattern}` must be a hostname or wildcard domain"),
            ));
        }
        let host = lower.strip_prefix("*.").unwrap_or(&lower);
        if host.is_empty()
            || host.starts_with('.')
            || host.ends_with('.')
            || host.contains("..")
            || host.contains('*')
            || host.contains(':')
            || !host.chars().all(|character| {
                character.is_ascii_alphanumeric() || matches!(character, '.' | '-')
            })
        {
            return Err(invalid(
                "permissions.network",
                format!("`{pattern}` is not a valid domain pattern"),
            ));
        }
    }
    Ok(())
}

fn validate_url_handler(handler: Option<&UrlHandler>) -> Result<(), ManifestError> {
    let Some(handler) = handler else {
        return Ok(());
    };
    if handler.enabled && handler.patterns.is_empty() {
        return Err(invalid(
            "urlHandler.patterns",
            "enabled urlHandler requires at least one pattern",
        ));
    }
    for pattern in &handler.patterns {
        if pattern.trim().is_empty()
            || pattern
                .chars()
                .any(|character| character.is_control() || character.is_whitespace())
        {
            return Err(invalid(
                "urlHandler.patterns",
                "patterns must be non-empty and contain no whitespace/control characters",
            ));
        }
    }
    Ok(())
}

fn validate_quality_options(options: &[QualityOption]) -> Result<(), ManifestError> {
    let mut seen = BTreeSet::new();
    for option in options {
        if option.id.trim().is_empty()
            || option
                .id
                .chars()
                .any(|character| character.is_control() || character.is_whitespace())
        {
            return Err(invalid(
                "qualityOptions",
                "every quality option needs a non-empty id without whitespace",
            ));
        }
        if !seen.insert(option.id.clone()) {
            return Err(ManifestError::Duplicate {
                field: "qualityOptions",
                value: option.id.clone(),
            });
        }
    }
    Ok(())
}

fn validate_settings(settings: &[SettingDef]) -> Result<(), ManifestError> {
    let mut seen = BTreeSet::new();
    for setting in settings {
        if setting.key.is_empty() || setting.key.len() > 128 {
            return Err(invalid(
                "settings",
                "every setting needs a key of at most 128 characters",
            ));
        }
        if !setting.key.chars().all(|character| {
            character.is_ascii_alphanumeric() || matches!(character, '_' | '.' | '-')
        }) {
            return Err(invalid(
                "settings",
                format!("setting key `{}` contains invalid characters", setting.key),
            ));
        }
        if !seen.insert(setting.key.clone()) {
            return Err(ManifestError::Duplicate {
                field: "settings",
                value: setting.key.clone(),
            });
        }
        if !SETTING_KINDS.contains(&setting.kind.as_str()) {
            return Err(invalid(
                "settings",
                format!(
                    "setting `{}` has unknown type `{}`",
                    setting.key, setting.kind
                ),
            ));
        }

        if setting.kind == "button" {
            if setting
                .action
                .as_deref()
                .map(str::trim)
                .unwrap_or("")
                .is_empty()
            {
                return Err(invalid(
                    "settings",
                    format!("button setting `{}` needs an action", setting.key),
                ));
            }
            if setting.default.is_some() {
                return Err(invalid(
                    "settings",
                    format!("button setting `{}` cannot declare a default", setting.key),
                ));
            }
            continue;
        }

        if setting.kind == "select" {
            if setting.options.is_empty() {
                return Err(invalid(
                    "settings",
                    format!("select setting `{}` needs non-empty options", setting.key),
                ));
            }
            let mut option_values = BTreeSet::new();
            for option in &setting.options {
                let Some(value) = option.as_str() else {
                    return Err(invalid(
                        "settings",
                        format!("select setting `{}` options must be strings", setting.key),
                    ));
                };
                if !option_values.insert(value.to_string()) {
                    return Err(ManifestError::Duplicate {
                        field: "settings",
                        value: format!("{}:{}", setting.key, value),
                    });
                }
            }
        }

        if let Some(default) = &setting.default {
            validate_setting_value(setting, default)?;
        }
    }
    Ok(())
}

/// Validate a value against the declared setting type/options.
pub fn validate_setting_value(setting: &SettingDef, value: &Value) -> Result<(), ManifestError> {
    let key = setting.key.clone();
    match setting.kind.as_str() {
        "string" | "text" | "password" => {
            if !value.is_string() {
                return Err(invalid(
                    "settings",
                    format!("setting `{key}` expects a string"),
                ));
            }
        }
        "number" => {
            if !value.is_number() {
                return Err(invalid(
                    "settings",
                    format!("setting `{key}` expects a number"),
                ));
            }
        }
        "boolean" => {
            if !value.is_boolean() {
                return Err(invalid(
                    "settings",
                    format!("setting `{key}` expects a boolean"),
                ));
            }
        }
        "select" => {
            let Some(text) = value.as_str() else {
                return Err(invalid(
                    "settings",
                    format!("setting `{key}` expects a string option"),
                ));
            };
            if !setting
                .options
                .iter()
                .any(|option| option.as_str() == Some(text))
            {
                return Err(invalid(
                    "settings",
                    format!("setting `{key}` value `{text}` is not a declared option"),
                ));
            }
        }
        "button" => {
            return Err(invalid(
                "settings",
                format!("button setting `{key}` cannot be assigned a value"),
            ));
        }
        other => {
            return Err(invalid(
                "settings",
                format!("setting `{key}` has unknown type `{other}`"),
            ));
        }
    }
    Ok(())
}
