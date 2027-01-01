//! The C functions. See `lan_drop.h`.

use std::{
    ffi::{c_char, c_void, CStr, CString},
    panic::{catch_unwind, AssertUnwindSafe},
    ptr,
};

use crate::{App, Event};

type Callback = extern "C" fn(context: *mut c_void, event: *const c_char);

struct Context(*mut c_void);

// SAFETY: the header requires a context that may be used from any thread until `lan_drop_stop`.
#[allow(unsafe_code)]
unsafe impl Send for Context {}
#[allow(unsafe_code)]
unsafe impl Sync for Context {}

fn emit(callback: Callback, context: &Context, event: &Event) {
    let json = serde_json::to_string(event)
        .ok()
        .and_then(|j| CString::new(j).ok());
    if let Some(json) = json {
        callback(context.0, json.as_ptr());
    }
}

/// # Safety
/// `text` is null, or a C string that stays valid during the call.
#[allow(unsafe_code)]
unsafe fn read<T: serde::de::DeserializeOwned>(text: *const c_char) -> Option<T> {
    if text.is_null() {
        return None;
    }
    // SAFETY: promised by the caller.
    let text = unsafe { CStr::from_ptr(text) };
    serde_json::from_slice(text.to_bytes()).ok()
}

/// # Safety
/// See `lan_drop.h`.
#[allow(unsafe_code)]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lan_drop_start(
    config: *const c_char,
    callback: Callback,
    context: *mut c_void,
) -> *mut App {
    let context = Context(context);
    // SAFETY: promised by the caller.
    let Some(config) = (unsafe { read(config) }) else {
        return ptr::null_mut();
    };
    let context = std::sync::Arc::new(context);
    let out = context.clone();
    let start = || App::start(config, move |event| emit(callback, &out, &event));
    match catch_unwind(AssertUnwindSafe(start)) {
        Ok(Ok(app)) => Box::into_raw(Box::new(app)),
        Ok(Err(e)) => {
            let text = format!("{e:#}");
            emit(callback, &context, &Event::Trouble { text });
            ptr::null_mut()
        }
        Err(_) => ptr::null_mut(),
    }
}

/// # Safety
/// See `lan_drop.h`.
#[allow(unsafe_code)]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lan_drop_do(app: *const App, command: *const c_char) -> bool {
    // SAFETY: promised by the caller.
    let (Some(app), Some(command)) = (unsafe { app.as_ref() }, unsafe { read(command) }) else {
        return false;
    };
    catch_unwind(AssertUnwindSafe(|| app.run(command))).is_ok()
}

/// # Safety
/// See `lan_drop.h`.
#[allow(unsafe_code)]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn lan_drop_stop(app: *mut App) {
    if !app.is_null() {
        // SAFETY: the pointer came from `lan_drop_start` and is given back once.
        let app = unsafe { Box::from_raw(app) };
        let _ = catch_unwind(AssertUnwindSafe(|| app.stop()));
    }
}
