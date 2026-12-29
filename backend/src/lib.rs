//! NS3 extension runtime and FFI bridge.
//!
//! The crate loads a JavaScript extension package (`.ns3ext` ZIP or a plain
//! directory), runs it inside QuickJS with a sandboxed host API, and exposes
//! everything through a small C ABI that Flutter talks to with `dart:ffi`.

mod auth;
mod env;
mod error;
mod ffi;
mod host;
pub mod manifest;
mod natives;
pub mod package;
pub mod proxy;
pub mod registry;
pub mod settings;
pub mod tagging;
pub mod trust;
pub mod version;

pub use error::{Ns3Error, Result};
pub use ffi::{
    Ns3Handle, ns3_call, ns3_destroy, ns3_free_string, ns3_get_settings, ns3_initialize,
    ns3_last_error, ns3_load, ns3_manifest_json, ns3_pkg_inspect, ns3_pkg_install, ns3_pkg_list,
    ns3_pkg_set_enabled, ns3_pkg_uninstall, ns3_proxy_configure, ns3_proxy_refresh,
    ns3_proxy_status, ns3_proxy_test, ns3_registry_cached, ns3_registry_fetch,
    ns3_registry_install, ns3_settings_read, ns3_settings_write, ns3_tag_read_audio,
    ns3_tag_write_audio,
};
pub use host::ExtensionHost;
pub use manifest::Manifest;
pub use package::{
    InstallOutcome, InstallSource, InstalledExtension, InstalledStore, PackageContents,
};
pub use registry::{RegistryCache, RegistryEntry, RegistryIndex};
pub use settings::SettingsStore;
pub use trust::TrustTier;
pub use version::{
    SUPPORTED_RUNTIME_FEATURES, compare_versions, host_supports_feature, parse_semver,
    split_feature, validate_feature_syntax,
};
