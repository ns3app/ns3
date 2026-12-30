//! Manifest-driven extension settings storage.
//!
//! Non-secret values live in `settings.json`; secret values live in a
//! separate `secrets.json` file and are omitted from public settings views.

use std::{
    fs,
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
};

use serde_json::{Map, Value};

use crate::{
    error::{Ns3Error, Result},
    manifest::{Manifest, ManifestError, validate_setting_value},
};

pub const SETTINGS_FILE: &str = "settings.json";
pub const SECRETS_FILE: &str = "secrets.json";

#[derive(Clone, Debug)]
pub struct SettingsStore {
    manifest: Manifest,
    data_dir: PathBuf,
    values: Map<String, Value>,
    secrets: Map<String, Value>,
}

impl SettingsStore {
    /// Load defaults + persisted overrides. Invalid persisted entries are
    /// ignored instead of preventing an extension from loading.
    pub fn load(manifest: &Manifest, data_dir: &Path) -> Result<Self> {
        fs::create_dir_all(data_dir)?;

        let mut store = Self {
            manifest: manifest.clone(),
            data_dir: data_dir.to_path_buf(),
            values: Map::new(),
            secrets: Map::new(),
        };

        for setting in &manifest.settings {
            if setting.kind == "button" {
                continue;
            }
            let Some(default) = &setting.default else {
                continue;
            };
            if validate_setting_value(setting, default).is_err() {
                continue;
            }
            if setting.secret {
                store.secrets.insert(setting.key.clone(), default.clone());
            } else {
                store.values.insert(setting.key.clone(), default.clone());
            }
        }

        let mut migrated = false;
        for (key, value) in load_map(&data_dir.join(SETTINGS_FILE)) {
            let Some(setting) = manifest.setting(&key) else {
                continue;
            };
            if setting.kind == "button" || validate_setting_value(setting, &value).is_err() {
                continue;
            }
            if setting.secret {
                // Upgrade older files that stored secrets in settings.json.
                store.secrets.insert(key, value);
                migrated = true;
            } else {
                store.values.insert(key, value);
            }
        }
        for (key, value) in load_map(&data_dir.join(SECRETS_FILE)) {
            let Some(setting) = manifest.setting(&key) else {
                continue;
            };
            if !setting.secret
                || setting.kind == "button"
                || validate_setting_value(setting, &value).is_err()
            {
                continue;
            }
            store.secrets.insert(key, value);
        }

        if migrated {
            store.save()?;
        }
        Ok(store)
    }

    pub fn manifest(&self) -> &Manifest {
        &self.manifest
    }

    pub fn data_dir(&self) -> &Path {
        &self.data_dir
    }

    /// Effective settings including secrets, for `initialize()` and internals.
    pub fn effective_value(&self) -> Value {
        let mut map = self.values.clone();
        for (key, value) in &self.secrets {
            map.insert(key.clone(), value.clone());
        }
        Value::Object(map)
    }

    /// Public settings view: no secret values.
    pub fn public_value(&self) -> Value {
        Value::Object(self.values.clone())
    }

    /// Keys that currently have a non-empty stored secret.
    pub fn secrets_set(&self) -> Vec<String> {
        let mut keys: Vec<String> = self
            .secrets
            .iter()
            .filter(|(_, value)| !is_empty_secret(value))
            .map(|(key, _)| key.clone())
            .collect();
        keys.sort();
        keys
    }

    pub fn debug_enabled(&self) -> bool {
        self.values
            .get("debug")
            .and_then(Value::as_bool)
            .or_else(|| self.secrets.get("debug").and_then(Value::as_bool))
            .unwrap_or(false)
    }

    pub fn effective_setting(&self, key: &str) -> Option<&Value> {
        self.values.get(key).or_else(|| self.secrets.get(key))
    }

    /// Validate and persist setting overrides.
    pub fn update(&mut self, overrides: &Map<String, Value>) -> Result<()> {
        validate_overrides(&self.manifest, overrides)
            .map_err(|error| Ns3Error::new(error.to_string()))?;

        for (key, value) in overrides {
            let Some(setting) = self.manifest.setting(key) else {
                continue;
            };
            if setting.secret {
                self.secrets.insert(key.clone(), value.clone());
            } else {
                self.values.insert(key.clone(), value.clone());
            }
        }
        self.save()
    }

    /// Public view returned by settings FFI: `{settings, secretsSet,
    /// missingRequired}`. Only the names of missing required settings (never
    /// values) are exposed.
    pub fn public_payload(&self) -> Value {
        serde_json::json!({
            "settings": self.public_value(),
            "secretsSet": self.secrets_set(),
            "missingRequired": self.missing_required(),
        })
    }

    /// Required (non-button) settings that have no non-empty value yet.
    pub fn missing_required(&self) -> Vec<String> {
        let mut missing: Vec<String> = self
            .manifest
            .settings
            .iter()
            .filter(|setting| setting.required && setting.kind != "button")
            .filter(|setting| {
                let value = self
                    .values
                    .get(&setting.key)
                    .or_else(|| self.secrets.get(&setting.key));
                match value {
                    None => true,
                    Some(value) => is_empty_secret(value),
                }
            })
            .map(|setting| setting.key.clone())
            .collect();
        missing.sort();
        missing
    }

    fn save(&self) -> Result<()> {
        fs::create_dir_all(&self.data_dir)?;
        atomic_write(
            &self.data_dir.join(SETTINGS_FILE),
            &serde_json::to_string_pretty(&Value::Object(self.values.clone()))?,
        )?;
        atomic_write(
            &self.data_dir.join(SECRETS_FILE),
            &serde_json::to_string_pretty(&Value::Object(self.secrets.clone()))?,
        )?;
        Ok(())
    }
}

/// Validate overrides against the manifest without persisting anything.
pub fn validate_overrides(
    manifest: &Manifest,
    overrides: &Map<String, Value>,
) -> std::result::Result<(), ManifestError> {
    for (key, value) in overrides {
        let Some(setting) = manifest.setting(key) else {
            return Err(ManifestError::InvalidField {
                field: "settings",
                message: format!("unknown setting `{key}`"),
            });
        };
        validate_setting_value(setting, value)?;
    }
    Ok(())
}

/// Stateless read used by the extension manager for disabled extensions.
pub fn read_settings_payload(manifest: &Manifest, data_dir: &Path) -> Result<Value> {
    Ok(SettingsStore::load(manifest, data_dir)?.public_payload())
}

/// Stateless write used by the extension manager for disabled extensions.
pub fn write_settings_payload(
    manifest: &Manifest,
    data_dir: &Path,
    overrides: &Map<String, Value>,
) -> Result<Value> {
    let mut store = SettingsStore::load(manifest, data_dir)?;
    store.update(overrides)?;
    Ok(store.public_payload())
}

fn is_empty_secret(value: &Value) -> bool {
    value.is_null() || value.as_str() == Some("")
}

fn load_map(path: &Path) -> Map<String, Value> {
    match fs::read_to_string(path) {
        Ok(text) => serde_json::from_str(&text).unwrap_or_default(),
        Err(_) => Map::new(),
    }
}

static SETTINGS_TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

fn atomic_write(path: &Path, content: &str) -> Result<()> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    let counter = SETTINGS_TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let tmp = path.with_extension(format!(
        "{}.{}.{}.tmp",
        path.extension()
            .and_then(|value| value.to_str())
            .unwrap_or("json"),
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

/// Helper for callers that need to check whether a key is a declared secret.
pub fn setting_is_secret(manifest: &Manifest, key: &str) -> bool {
    manifest
        .setting(key)
        .map(|setting| setting.secret && setting.kind != "button")
        .unwrap_or(false)
}
