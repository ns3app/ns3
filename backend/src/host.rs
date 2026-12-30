use std::{
    io::Read,
    path::{Path, PathBuf},
    sync::Arc,
};

use rquickjs::{CaughtError, Context, Ctx, Function, Runtime};
use serde_json::Value;

use crate::{
    env::Env,
    error::{Ns3Error, Result},
    manifest::Manifest,
    natives,
};

const PRELUDE: &str = include_str!("prelude.js");

/// A loaded extension running inside its own QuickJS context.
pub struct ExtensionHost {
    runtime: Runtime,
    context: Context,
    env: Arc<Env>,
    manifest: Manifest,
    initialize_result: Value,
}

impl ExtensionHost {
    /// Load an extension from a `.ns3ext` ZIP file or a directory and run
    /// its `initialize()` hook.
    pub fn load(extension_path: &Path, data_dir: &Path) -> Result<Self> {
        let (manifest_text, script) = read_extension(extension_path)?;
        let manifest: Manifest = serde_json::from_str(&manifest_text)?;
        manifest
            .validate()
            .map_err(|error| Ns3Error::new(format!("invalid manifest: {error}")))?;
        manifest
            .ensure_compatible(
                crate::version::DEFAULT_APP_VERSION,
                crate::version::SUPPORTED_RUNTIME_FEATURES,
            )
            .map_err(|error| Ns3Error::new(format!("unsupported extension: {error}")))?;

        let extension_dir = data_dir.join(&manifest.name);
        let env = Arc::new(Env::new(extension_dir, manifest.clone())?);

        let runtime = Runtime::new()?;
        runtime.set_memory_limit(128 * 1024 * 1024);
        // Keep stack limit safely below Android/Dart worker thread stacks (~1 MiB)
        // while refreshing stack_top on every call (isolates migrate across OS threads).
        runtime.set_max_stack_size(512 * 1024);
        let context = Context::full(&runtime)?;

        context.with(|ctx| -> Result<()> {
            update_stack_top(&ctx);
            natives::install(&ctx, env.clone()).map_err(|e| format_js_error(&ctx, e))?;
            ctx.eval::<(), _>(PRELUDE)
                .map_err(|e| format_js_error(&ctx, e))?;
            ctx.eval::<(), _>(script.as_str())
                .map_err(|e| format_js_error(&ctx, e))?;
            Ok(())
        })?;

        let mut host = Self {
            runtime,
            context,
            env,
            manifest,
            initialize_result: Value::Null,
        };

        let config = host.env.settings_value();
        host.initialize_result = match host.call("initialize", &[config]) {
            Ok(value) => value,
            Err(error) => {
                eprintln!("[ns3] initialize failed: {error}");
                serde_json::json!({ "error": error.to_string() })
            }
        };

        Ok(host)
    }

    pub fn manifest(&self) -> &Manifest {
        &self.manifest
    }

    pub fn initialize_result(&self) -> &Value {
        &self.initialize_result
    }

    /// Merge user settings and re-run the extension's `initialize()`.
    pub fn initialize(&mut self, overrides: Value) -> Result<Value> {
        let map = overrides.as_object().cloned().unwrap_or_default();
        let settings = self.env.update_settings(&map)?;
        let result = self.call("initialize", &[settings])?;
        self.initialize_result = result.clone();
        Ok(result)
    }

    /// Current public (non-secret) settings: manifest defaults + user overrides.
    pub fn settings(&self) -> Value {
        self.env.public_settings()
    }

    /// Invoke a function registered through `registerExtension()`.
    ///
    /// If the method returns a Promise (or `async` function result), the
    /// QuickJS job queue is pumped until it settles. A pending Promise with no
    /// more runnable jobs fails fast instead of blocking forever.
    pub fn call(&self, method: &str, args: &[Value]) -> Result<Value> {
        let args_json = serde_json::to_string(args)?;

        self.context.with(|ctx| {
            // Dart isolates may resume on a different OS thread between messages;
            // refresh QuickJS's recorded stack_top so stack overflow checks stay valid.
            update_stack_top(&ctx);
            let function: Function = ctx
                .globals()
                .get("__call")
                .map_err(|e| format_js_error(&ctx, e))?;
            let output: String = function
                .call((method, args_json))
                .map_err(|e| format_js_error(&ctx, e))?;
            let value: Value = serde_json::from_str(&output)?;
            if let Some(error) = value.get("__error") {
                return Err(Ns3Error::new(
                    error.as_str().unwrap_or("extension error").to_string(),
                ));
            }

            let Some(pending_id) = value.get("__pending").and_then(Value::as_u64) else {
                return Ok(value);
            };

            let take_pending: Function = ctx
                .globals()
                .get("__takePendingCall")
                .map_err(|e| format_js_error(&ctx, e))?;
            let pending_value: rquickjs::Value = take_pending
                .call((pending_id,))
                .map_err(|e| format_js_error(&ctx, e))?;
            let promise = pending_value
                .as_promise()
                .cloned()
                .ok_or_else(|| Ns3Error::new("internal error: pending call is not a Promise"))?;
            let settled: String = promise.finish().map_err(|error| {
                if matches!(error, rquickjs::Error::WouldBlock) {
                    Ns3Error::new(format!(
                        "extension call `{method}` returned an unresolved Promise"
                    ))
                } else {
                    format_js_error(&ctx, error)
                }
            })?;
            let envelope: Value = serde_json::from_str(&settled)?;
            if let Some(error) = envelope.get("__error") {
                return Err(Ns3Error::new(
                    error.as_str().unwrap_or("extension error").to_string(),
                ));
            }
            Ok(envelope.get("__result").cloned().unwrap_or(Value::Null))
        })
    }

    /// Directory that holds this extension's storage and logs.
    pub fn data_dir(&self) -> &PathBuf {
        &self.env.data_dir
    }

    // Keep the runtime field alive (QuickJS owns the context memory).
    #[allow(dead_code)]
    fn keep_runtime(&self) -> &Runtime {
        &self.runtime
    }
}

fn update_stack_top(ctx: &Ctx<'_>) {
    unsafe {
        let rt = rquickjs::qjs::JS_GetRuntime(ctx.as_raw().as_ptr());
        rquickjs::qjs::JS_UpdateStackTop(rt);
    }
}

pub(crate) fn format_js_error(ctx: &Ctx<'_>, error: rquickjs::Error) -> Ns3Error {
    match CaughtError::from_error(ctx, error) {
        CaughtError::Exception(ex) => {
            let msg = ex.message().unwrap_or_else(|| ex.to_string());
            match ex.stack() {
                Some(stack) if !stack.trim().is_empty() => {
                    Ns3Error::new(format!("js error: {msg}\n{stack}"))
                }
                _ => Ns3Error::new(format!("js error: {msg}")),
            }
        }
        other => Ns3Error::new(format!("js error: {other}")),
    }
}

fn read_extension(path: &Path) -> Result<(String, String)> {
    if path.is_dir() {
        let manifest = read_bounded_file(
            &path.join("manifest.json"),
            crate::package::MAX_MANIFEST_BYTES,
        )?;
        let script =
            read_bounded_file(&path.join("index.js"), crate::package::MAX_SCRIPT_BYTES)?;
        return Ok((manifest, script));
    }

    let file = std::fs::File::open(path)?;
    let mut archive = zip::ZipArchive::new(file)?;
    let manifest = read_zip_entry(
        &mut archive,
        "manifest.json",
        crate::package::MAX_MANIFEST_BYTES,
    )?;
    let script = read_zip_entry(
        &mut archive,
        "index.js",
        crate::package::MAX_SCRIPT_BYTES,
    )?;
    Ok((manifest, script))
}

fn read_bounded_file(path: &Path, limit: usize) -> Result<String> {
    let mut file = std::fs::File::open(path)?;
    let mut bytes = Vec::new();
    file.by_ref()
        .take(limit as u64 + 1)
        .read_to_end(&mut bytes)?;
    if bytes.len() > limit {
        return Err(Ns3Error::new(format!(
            "`{}` exceeds the {limit} byte limit",
            path.display()
        )));
    }
    String::from_utf8(bytes)
        .map_err(|_| Ns3Error::new(format!("`{}` is not valid UTF-8", path.display())))
}

fn read_zip_entry<R: Read + std::io::Seek>(
    archive: &mut zip::ZipArchive<R>,
    name: &str,
    limit: usize,
) -> Result<String> {
    let mut entry = archive
        .by_name(name)
        .map_err(|_| Ns3Error::new(format!("missing {name} in extension package")))?;
    if entry.encrypted() {
        return Err(Ns3Error::new(
            "encrypted extension packages are not supported",
        ));
    }
    if entry.size() > limit as u64 {
        return Err(Ns3Error::new(format!(
            "`{name}` exceeds the {limit} byte limit"
        )));
    }
    let mut bytes = Vec::new();
    entry
        .by_ref()
        .take(limit as u64 + 1)
        .read_to_end(&mut bytes)?;
    if bytes.len() > limit {
        return Err(Ns3Error::new(format!(
            "`{name}` exceeds the {limit} byte limit"
        )));
    }
    String::from_utf8(bytes)
        .map_err(|_| Ns3Error::new(format!("`{name}` is not valid UTF-8")))
}
