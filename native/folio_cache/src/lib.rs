//! One SHA-256 state per prepared cache prefix or file. Only file scans
//! call update. Computing a digest never advances the shared cache prefix.
#![deny(unsafe_op_in_unsafe_fn)]

use sha2::{Digest, Sha256};
use std::{ffi::c_void, ptr, slice};

// Keep calls bounded. Larger inputs use the Dart implementation.
const MAX_BYTES: usize = 1 << 20;

/// Returns an owned SHA-256 state or null. No Dart buffer is retained.
///
/// # Safety
/// Input must be readable for len bytes for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn folio_sha256_new_v1(input: *const u8, len: usize) -> *mut c_void {
    if input.is_null() || len > MAX_BYTES {
        return ptr::null_mut();
    }
    let bytes = unsafe { slice::from_raw_parts(input, len) };
    Box::into_raw(Box::new(Sha256::new_with_prefix(bytes))).cast()
}

/// Append a chunk to a file scan. Invalid arguments leave the state unchanged.
///
/// # Safety
/// The caller must have exclusive access to a live state and input must be
/// readable for len bytes. Never use this on a shared cache prefix.
#[no_mangle]
pub unsafe extern "C" fn folio_sha256_update_v1(
    handle: *mut c_void,
    input: *const u8,
    len: usize,
) -> i32 {
    if handle.is_null() || input.is_null() || len > MAX_BYTES {
        return 0;
    }
    let hash = unsafe { &mut *handle.cast::<Sha256>() };
    hash.update(unsafe { slice::from_raw_parts(input, len) });
    1
}

/// Returns 1 after writing 32 digest bytes, or 0 without modifying the output.
///
/// # Safety
/// The handle must remain live for the whole call. The suffix must be readable
/// for len bytes and the independent destination writable for 32 bytes.
#[no_mangle]
pub unsafe extern "C" fn folio_sha256_digest_v1(
    handle: *const c_void,
    suffix: *const u8,
    len: usize,
    output: *mut u8,
    capacity: usize,
) -> i32 {
    if handle.is_null() || suffix.is_null() || output.is_null() || len > MAX_BYTES || capacity < 32
    {
        return 0;
    }
    let prefix = unsafe { &*handle.cast::<Sha256>() };
    let bytes = unsafe { slice::from_raw_parts(suffix, len) };
    let hash = prefix.clone().chain_update(bytes).finalize();
    unsafe { ptr::copy_nonoverlapping(hash.as_ptr(), output, hash.len()) };
    1
}

/// # Safety
/// Called once per handle after its final use, or with a null pointer.
#[no_mangle]
pub unsafe extern "C" fn folio_sha256_free_v1(handle: *mut c_void) {
    if !handle.is_null() {
        drop(unsafe { Box::from_raw(handle.cast::<Sha256>()) });
    }
}

#[cfg(test)]
mod tests;
