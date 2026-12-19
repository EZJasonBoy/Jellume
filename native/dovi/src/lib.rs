use dolby_vision::rpu::{ConversionMode, dovi_rpu::DoviRpu};
use std::{panic::catch_unwind, ptr, slice};

fn convert(nal: &[u8]) -> Option<Vec<u8>> {
    // libdovi also accepts raw RPU payloads, Annex B and other profiles.
    // Only a complete Profile 7 HEVC NAL is eligible for this retry.
    if !nal.starts_with(&[0x7c, 1, 0x19]) {
        return None;
    }
    let mut rpu = DoviRpu::parse_unspec62_nalu(nal).ok()?;
    if rpu.dovi_profile != 7 {
        return None;
    }
    rpu.convert_with_mode(ConversionMode::To81).ok()?;
    rpu.write_hevc_unspec62_nalu().ok()
}

/// Returns the NAL size, or zero if the caller should retry without RPU data.
///
/// # Safety
/// The caller supplies separate input and output buffers valid for `len` bytes
/// for this call. Neither pointer is retained or freed by Rust.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn jellume_dovi_profile81(
    input: *const u8,
    len: usize,
    output: *mut u8,
) -> usize {
    if input.is_null() || output.is_null() || !(25..=8192).contains(&len) {
        return 0;
    }
    let nal = unsafe { slice::from_raw_parts(input, len) };
    // Keep malformed metadata and parser panics on the same HDR10 retry path.
    let Ok(Some(bytes)) = catch_unwind(|| convert(nal)) else {
        return 0;
    };
    if bytes.len() > len {
        return 0;
    }
    unsafe { ptr::copy_nonoverlapping(bytes.as_ptr(), output, bytes.len()) };
    bytes.len()
}
