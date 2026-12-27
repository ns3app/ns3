//! Version and runtime-feature helpers for extension manifests.

use std::cmp::Ordering;

use semver::Version;

use crate::manifest::ManifestError;

/// App version used when the host does not pass an explicit version.
pub const DEFAULT_APP_VERSION: &str = "1.0.0";

/// Runtime features this P0 host actually implements.
///
/// Features are negotiated explicitly: a manifest asking for an unknown
/// feature (`signedSession@3`, for example) is rejected with a clear message
/// instead of failing later in a confusing way.
pub const SUPPORTED_RUNTIME_FEATURES: &[&str] = &[
    "http@1",
    "storage@1",
    "file@1",
    "auth@1",
    "utils@1",
    "fetch@1",
];

/// Parse a semantic version, accepting an optional leading `v`.
pub fn parse_semver(field: &'static str, value: &str) -> Result<Version, ManifestError> {
    let trimmed = value.trim();
    let trimmed = trimmed.strip_prefix('v').unwrap_or(trimmed);
    Version::parse(trimmed).map_err(|error| ManifestError::InvalidVersion {
        field,
        value: value.to_string(),
        message: error.to_string(),
    })
}

/// Compare two semantic version strings.
pub fn compare_versions(a: &str, b: &str) -> Result<Ordering, ManifestError> {
    let left = parse_semver("version", a)?;
    let right = parse_semver("version", b)?;
    Ok(left.cmp(&right))
}

/// Split a runtime feature id such as `signedSession@3`.
pub fn split_feature(feature: &str) -> Option<(&str, &str)> {
    let (name, version) = feature.rsplit_once('@')?;
    if name.is_empty() || version.is_empty() {
        return None;
    }
    if !name
        .chars()
        .all(|character| character.is_ascii_alphanumeric() || matches!(character, '_' | '.' | '-'))
    {
        return None;
    }
    if !version.chars().all(|character| character.is_ascii_digit()) {
        return None;
    }
    Some((name, version))
}

/// Validate the syntax of a runtime feature requirement.
pub fn validate_feature_syntax(feature: &str) -> Result<(), ManifestError> {
    if split_feature(feature).is_some() {
        Ok(())
    } else {
        Err(ManifestError::InvalidField {
            field: "requiredRuntimeFeatures",
            message: format!("'{feature}' is not a valid feature id (expected name@major)"),
        })
    }
}

/// True when the host advertises the exact requested feature.
pub fn host_supports_feature(requested: &str, supported: &[&str]) -> bool {
    supported.iter().any(|candidate| *candidate == requested)
}
