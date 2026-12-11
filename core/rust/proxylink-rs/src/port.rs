//! The Rust port of `internal/proxylink/`.

#![forbid(unsafe_code)]

use std::sync::LazyLock;

use regex::bytes::Regex as BytesRegex;

const UTF8_BOM: [u8; 3] = [0xef, 0xbb, 0xbf];

static SCHEME_PREFIX: LazyLock<Result<BytesRegex, regex::Error>> =
    LazyLock::new(|| BytesRegex::new(r"(?-u)^[A-Za-z][A-Za-z0-9+.-]*://"));

/// Port of `LooksLikeShareLinks` (`internal/proxylink/subscription.go:22`).
pub fn looks_like_share_links(head: Vec<i64>) -> Result<bool, String> {
    let raw: Vec<u8> = head
        .into_iter()
        .map(|b| u8::try_from(b).map_err(|_| format!("byte out of range: {b}")))
        .collect::<Result<Vec<u8>, _>>()?;
    let no_bom = raw.strip_prefix(&UTF8_BOM).unwrap_or(&raw);
    let Some(start) = no_bom
        .iter()
        .position(|b| !matches!(b, b' ' | b'\t' | b'\r' | b'\n'))
    else {
        return Ok(false);
    };
    let text = &no_bom[start..];
    let line = match text.iter().position(|&b| b == b'\n') {
        Some(pos) => &text[..pos],
        None => text,
    };
    let re = SCHEME_PREFIX.as_ref().map_err(|e| e.to_string())?;
    if re.is_match(line) {
        return Ok(true);
    }
    Ok(text.iter().all(|&c| {
        c.is_ascii_alphanumeric()
            || matches!(
                c,
                b'+' | b'/' | b'=' | b'-' | b'_' | b'\r' | b'\n' | b' ' | b'\t'
            )
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bytes_arg(raw: &[u8]) -> Vec<i64> {
        raw.iter().map(|&b| i64::from(b)).collect()
    }

    #[test]
    fn empty_bom_and_whitespace_boundaries() {
        assert_eq!(looks_like_share_links(bytes_arg(b"")), Ok(false));
        assert_eq!(looks_like_share_links(bytes_arg(b" \t\r\n")), Ok(false));
        assert_eq!(
            looks_like_share_links(bytes_arg(b"\xef\xbb\xbf")),
            Ok(false)
        );
        assert_eq!(
            looks_like_share_links(bytes_arg(b"\xef\xbb\xbf \t\r\n")),
            Ok(false)
        );
        assert_eq!(
            looks_like_share_links(bytes_arg(b"\xef\xbb\xbfss://abc")),
            Ok(true)
        );
        assert_eq!(
            looks_like_share_links(bytes_arg(b"\xef\xbb\xbf\xef\xbb\xbfss://abc")),
            Ok(false)
        );
        assert_eq!(
            looks_like_share_links(bytes_arg(b" \xef\xbb\xbfss://abc")),
            Ok(false)
        );
        assert_eq!(
            looks_like_share_links(bytes_arg(b"\x0bss://abc")),
            Ok(false)
        );
        assert_eq!(
            looks_like_share_links(bytes_arg("\u{00a0}ss://abc".as_bytes())),
            Ok(false)
        );
    }

    #[test]
    fn scheme_prefix_and_base64_rules() {
        assert_eq!(looks_like_share_links(bytes_arg(b"a://")), Ok(true));
        assert_eq!(
            looks_like_share_links(bytes_arg(b"Z0+.-://\xff\xfe")),
            Ok(true)
        );
        assert_eq!(
            looks_like_share_links(bytes_arg(b"ss://foo\n# not:base64")),
            Ok(true)
        );
        assert_eq!(
            looks_like_share_links(bytes_arg(b"notscheme\nss://foo")),
            Ok(false)
        );
        assert_eq!(looks_like_share_links(bytes_arg(b"0://x")), Ok(false));
        assert_eq!(
            looks_like_share_links(bytes_arg(b"proxies:\n  - a\n")),
            Ok(false)
        );
        assert_eq!(
            looks_like_share_links(bytes_arg(b"bm90IGEgbGluaw==\n")),
            Ok(true)
        );
        assert_eq!(looks_like_share_links(bytes_arg(b"abc\x0bdef")), Ok(false));
        assert_eq!(looks_like_share_links(bytes_arg(b"abc\x0cdef")), Ok(false));
        assert_eq!(looks_like_share_links(bytes_arg(b"abc:def")), Ok(false));
        assert!(looks_like_share_links(vec![-1]).is_err());
        assert!(looks_like_share_links(vec![256]).is_err());
    }
}
