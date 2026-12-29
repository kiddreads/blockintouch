//! Blockintouch's on-device preparation: C entry points over `horizon_prepare::facts::assemble`,
//! Horizon's preparation without Java (docs/prepare-without-java.md in horizon-rust/horizon).
//!
//! The app downloads the player's own files from Mojang (client jar, asset index, asset objects)
//! and the facts archive (the computed tables, made once per version in CI), then calls
//! [`bit_prepare_assemble`], which writes the resources folder Horizon plays with. Nothing here
//! runs Java: the JVM-only steps (exporters, data generator) are what the facts archive carries.

use std::ffi::{c_char, c_void, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};

/// Called with progress (0..1, or a negative fraction for a log line only) and a log line (may
/// be null). Called on the thread that called [`bit_prepare_assemble`].
pub type BitProgress = extern "C" fn(context: *mut c_void, fraction: f32, message: *const c_char);

/// The preparer's output version: a facts archive is only read by a preparer with the same one.
#[no_mangle]
pub extern "C" fn bit_prepare_output_version() -> u32 {
    horizon_prepare::OUTPUT_VERSION
}

/// The resources layout this preparer writes (`horizon-resources.json`'s schema).
#[no_mangle]
pub extern "C" fn bit_prepare_schema() -> i64 {
    horizon_prepare::SCHEMA
}

/// Assembles Horizon's resources at `output` from the facts archive, the pinned client jar and
/// the asset index (its store is `assets_dir`, or the folder above the index's `indexes/` when
/// null). Returns null on success, else an error message to free with [`bit_prepare_free`].
///
/// # Safety
/// Every non-null pointer is a valid NUL-terminated UTF-8 path; `facts`, `client_jar`,
/// `asset_index` and `output` are not null. `progress` may be null.
#[no_mangle]
pub unsafe extern "C" fn bit_prepare_assemble(
    facts: *const c_char,
    client_jar: *const c_char,
    asset_index: *const c_char,
    assets_dir: *const c_char,
    output: *const c_char,
    progress: Option<BitProgress>,
    context: *mut c_void,
) -> *mut c_char {
    let path = |p: *const c_char| -> Option<PathBuf> {
        if p.is_null() {
            None
        } else {
            // SAFETY: the caller passes valid C strings.
            Some(PathBuf::from(unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()))
        }
    };
    let (Some(facts), Some(client_jar), Some(asset_index), Some(output)) =
        (path(facts), path(client_jar), path(asset_index), path(output))
    else {
        return error("a required path is missing");
    };
    let assets_dir = path(assets_dir);
    let context = context as usize;
    let send = move |fraction: f32, message: Option<&str>| {
        if let Some(callback) = progress {
            let text = message.and_then(|m| CString::new(m.replace('\0', " ")).ok());
            callback(
                context as *mut c_void,
                fraction,
                text.as_ref().map_or(std::ptr::null(), |t| t.as_ptr()),
            );
        }
    };
    let log = |line: &str| send(-1.0, Some(line));
    let report = |fraction: f32| send(fraction, None);
    let result = catch_unwind(AssertUnwindSafe(|| {
        let sources = horizon_prepare::facts::Sources {
            facts: &facts,
            client_jar: &client_jar,
            asset_index: &asset_index,
            assets_dir: assets_dir.as_deref(),
        };
        horizon_prepare::facts::assemble(&sources, Path::new(&output), &log, &report)
    }));
    match result {
        Ok(Ok(_)) => std::ptr::null_mut(),
        Ok(Err(message)) => error(&message),
        Err(panic) => {
            let reason = panic
                .downcast_ref::<String>()
                .cloned()
                .or_else(|| panic.downcast_ref::<&str>().map(|s| s.to_string()))
                .unwrap_or_else(|| "unknown".into());
            error(&format!("the preparer stopped unexpectedly: {reason}"))
        }
    }
}

/// Frees an error [`bit_prepare_assemble`] returned.
///
/// # Safety
/// `message` is null or a pointer [`bit_prepare_assemble`] returned, freed once.
#[no_mangle]
pub unsafe extern "C" fn bit_prepare_free(message: *mut c_char) {
    if !message.is_null() {
        // SAFETY: made by CString::into_raw below.
        drop(unsafe { CString::from_raw(message) });
    }
}

fn error(message: &str) -> *mut c_char {
    CString::new(message.replace('\0', " "))
        .unwrap_or_default()
        .into_raw()
}
