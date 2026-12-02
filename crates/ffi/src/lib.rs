//! # akshara-ffi
//!
//! The C ABI used by the Flutter UI (through `dart:ffi`) to talk to the Rust
//! cores. The whole interface is three functions:
//!
//! ```c
//! uint8_t *akshara_alloc(size_t len);                 // buffer for a request
//! void     akshara_free(uint8_t *ptr, size_t len);    // free any buffer
//! uint8_t *akshara_call(const uint8_t *req, size_t len, size_t *out_len);
//! ```
//!
//! `akshara_call` takes a UTF-8 JSON request and returns a newly allocated UTF-8
//! JSON response whose length is written to `*out_len`; the caller frees it
//! with `akshara_free`. A JSON protocol keeps the unsafe surface tiny (these
//! functions are the only `unsafe` code in the project), needs no code
//! generator, and works identically on every platform.
//!
//! The operations are documented in `docs/ffi-protocol.md`; the dispatcher
//! is in [`api`].

pub mod api;
pub mod assist;
mod file_text;

pub use api::handle;

use std::alloc::{alloc_zeroed, dealloc, Layout};

/// Every buffer is aligned for any simple type, because the app also uses
/// one for the `size_t` that `akshara_call` writes.
const ALIGN: usize = 16;

/// A new zeroed buffer, or null for `len == 0` or when there is no memory.
#[allow(unsafe_code)]
fn allocate(len: usize) -> *mut u8 {
    match Layout::from_size_align(len, ALIGN) {
        // SAFETY: the layout has a size other than zero.
        Ok(layout) if len > 0 => unsafe { alloc_zeroed(layout) },
        _ => std::ptr::null_mut(),
    }
}

/// Allocates a zeroed buffer of `len` bytes for a request, aligned to 16
/// bytes. Free it with [`akshara_free`]. Returns null for `len == 0` or
/// absurd sizes, or when there is not enough memory.
#[no_mangle]
#[allow(unsafe_code)]
pub extern "C" fn akshara_alloc(len: usize) -> *mut u8 {
    if len > api::MAX_REQUEST_LEN {
        return std::ptr::null_mut();
    }
    allocate(len)
}

/// Frees a buffer returned by [`akshara_alloc`] or [`akshara_call`].
///
/// # Safety
///
/// `ptr` must come from `akshara_alloc(len)` or be the result of `akshara_call` with
/// `len` its reported length, and must not be used afterwards. Null is
/// ignored.
#[no_mangle]
#[allow(unsafe_code)]
pub unsafe extern "C" fn akshara_free(ptr: *mut u8, len: usize) {
    if ptr.is_null() || len == 0 {
        return;
    }
    if let Ok(layout) = Layout::from_size_align(len, ALIGN) {
        // SAFETY: per the contract, `ptr` came from `allocate(len)`, which
        // used the same layout, and is not used again.
        unsafe { dealloc(ptr, layout) };
    }
}

/// Executes a JSON request and returns the JSON response.
///
/// # Safety
///
/// `req` must point to `len` readable bytes (or be null with `len == 0`) and
/// `out_len` must point to writable memory for one `usize`. The returned
/// buffer must be released with `akshara_free(ptr, *out_len)`. It is null
/// (and `*out_len` is 0) if there is not enough memory for it.
#[no_mangle]
#[allow(unsafe_code)]
pub unsafe extern "C" fn akshara_call(req: *const u8, len: usize, out_len: *mut usize) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    let request: &[u8] = if req.is_null() || len == 0 {
        &[]
    } else {
        // SAFETY: the caller guarantees `req` points to `len` readable bytes
        // that stay valid for the duration of this call.
        unsafe { std::slice::from_raw_parts(req, len) }
    };
    // `handle` catches panics in the cores; this also covers `handle`
    // itself, because unwinding out of this function would end the app.
    let response = std::panic::catch_unwind(|| handle(request))
        .unwrap_or_else(|_| br#"{"ok":false,"error":{"kind":"internal","message":"internal error"}}"#.to_vec());
    let ptr = allocate(response.len());
    let written = if ptr.is_null() { 0 } else { response.len() };
    // SAFETY: `ptr` has room for `written` bytes (none if it is null) and is
    // new, so it does not overlap `response`. The caller guarantees that
    // `out_len` is valid for writes; it need not be aligned.
    unsafe {
        std::ptr::copy_nonoverlapping(response.as_ptr(), ptr, written);
        out_len.write_unaligned(written);
    }
    ptr
}
