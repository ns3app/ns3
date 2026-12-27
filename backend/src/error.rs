use std::fmt;

/// Error type shared by the runtime and the FFI layer.
#[derive(Debug)]
pub struct Ns3Error(pub String);

impl Ns3Error {
    pub fn new(message: impl Into<String>) -> Self {
        Self(message.into())
    }
}

impl fmt::Display for Ns3Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Ns3Error {}

impl From<String> for Ns3Error {
    fn from(value: String) -> Self {
        Self(value)
    }
}

impl From<&str> for Ns3Error {
    fn from(value: &str) -> Self {
        Self(value.to_string())
    }
}

impl From<rquickjs::Error> for Ns3Error {
    fn from(value: rquickjs::Error) -> Self {
        Self(format!("js error: {value}"))
    }
}

impl From<serde_json::Error> for Ns3Error {
    fn from(value: serde_json::Error) -> Self {
        Self(format!("json error: {value}"))
    }
}

impl From<std::io::Error> for Ns3Error {
    fn from(value: std::io::Error) -> Self {
        Self(format!("io error: {value}"))
    }
}

impl From<zip::result::ZipError> for Ns3Error {
    fn from(value: zip::result::ZipError) -> Self {
        Self(format!("zip error: {value}"))
    }
}

impl From<reqwest::Error> for Ns3Error {
    fn from(value: reqwest::Error) -> Self {
        let mut message = format!("http error: {value}");
        let mut source = std::error::Error::source(&value);
        while let Some(error) = source {
            message.push_str(": ");
            message.push_str(&error.to_string());
            source = error.source();
        }
        Self(message)
    }
}

pub type Result<T> = std::result::Result<T, Ns3Error>;
