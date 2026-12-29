use super::*;

#[test]
fn streaming_updates_match_a_single_digest() {
    let data = vec![0xde; MAX_BYTES * 2 + 77];
    for size in [1, 63, 64, 65, 262144, MAX_BYTES] {
        unsafe {
            let mut out = [0_u8; 32];
            let handle = folio_sha256_new_v1(data.as_ptr(), 0);
            assert!(!handle.is_null());
            assert_eq!(folio_sha256_update_v1(ptr::null_mut(), data.as_ptr(), 1), 0);
            assert_eq!(folio_sha256_update_v1(handle, ptr::null(), 0), 0);
            assert_eq!(
                folio_sha256_update_v1(handle, data.as_ptr(), MAX_BYTES + 1),
                0
            );
            for chunk in data.chunks(size) {
                assert_eq!(
                    folio_sha256_update_v1(handle, chunk.as_ptr(), chunk.len()),
                    1
                );
            }
            assert_eq!(
                folio_sha256_digest_v1(handle, data.as_ptr(), 0, out.as_mut_ptr(), out.len()),
                1
            );
            assert_eq!(&out[..], &Sha256::digest(&data)[..]);
            folio_sha256_free_v1(handle);
        }
    }
}

#[test]
fn shared_prefix_never_advances_across_blocks() {
    for prefix in [
        b"a".to_vec(),
        vec![0; 64],
        "译名 | O’Connor 📝\n".repeat(2000).into_bytes(),
    ] {
        unsafe {
            let handle = folio_sha256_new_v1(prefix.as_ptr(), prefix.len());
            assert!(!handle.is_null());
            for suffix in ["bc", "章一", "b|c", "", "🌊", "bc"] {
                let mut out = [0xa5; 34];
                let result = folio_sha256_digest_v1(
                    handle,
                    suffix.as_ptr(),
                    suffix.len(),
                    out.as_mut_ptr().add(1),
                    32,
                );
                assert_eq!(result, 1);
                assert_eq!(
                    &out[1..33],
                    &Sha256::digest([&prefix[..], suffix.as_bytes()].concat())[..]
                );
                assert_eq!((out[0], out[33]), (0xa5, 0xa5));
            }
            folio_sha256_free_v1(handle);
        }
    }
}

#[test]
fn invalid_arguments_do_not_write_to_output() {
    use std::ptr::{null, null_mut};
    unsafe {
        assert!(folio_sha256_new_v1(null(), 1).is_null());
        assert!(folio_sha256_new_v1(b"a".as_ptr(), usize::MAX).is_null());
        let p = folio_sha256_new_v1(b"a".as_ptr(), 1);
        let mut out = [0x89; 32];
        assert_eq!(
            folio_sha256_digest_v1(p, b"b".as_ptr(), 1, out.as_mut_ptr(), 31),
            0
        );
        assert_eq!(
            folio_sha256_digest_v1(p, null(), 3, out.as_mut_ptr(), 32),
            0
        );
        assert_eq!(
            folio_sha256_digest_v1(p, b"b".as_ptr(), usize::MAX, out.as_mut_ptr(), 32),
            0
        );
        assert_eq!(
            folio_sha256_digest_v1(p, b"b".as_ptr(), 1, null_mut(), 32),
            0
        );
        assert_eq!(
            folio_sha256_digest_v1(null(), b"b".as_ptr(), 1, out.as_mut_ptr(), 32),
            0
        );
        assert_eq!(out, [0x89; 32]);
        folio_sha256_free_v1(p);
        folio_sha256_free_v1(null_mut());
    }
}
