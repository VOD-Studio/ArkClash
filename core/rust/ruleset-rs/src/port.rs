//! The Rust port of `internal/ruleset/`.

#![forbid(unsafe_code)]

use std::sync::LazyLock;

use regex::Regex;
use regex::bytes::Regex as BytesRegex;

const MANAGED_PREFIX: &str = "__arkclash_ruleset_";
const MRS_MAGIC: [u8; 4] = [0x28, 0xb5, 0x2f, 0xfd];
const UTF8_BOM: [u8; 3] = [0xef, 0xbb, 0xbf];

static ID_PATTERN: LazyLock<Result<Regex, regex::Error>> =
    LazyLock::new(|| Regex::new(r"^[a-z0-9][a-z0-9-]{0,79}$"));

// Go RE2 `\s` matches ASCII [\t\n\f\r ] only (excluding \v and Unicode spaces),
// while `(?i)` uses Unicode simple case folding, matching Rust `regex` `(?i)`.
static NON_PORTABLE_CHILD: LazyLock<Result<Regex, regex::Error>> = LazyLock::new(|| {
    Regex::new(r"(?i)\([\t\n\f\r ]*(RULE-SET|SUB-RULE|UID|PROCESS-[A-Z-]+)[\t\n\f\r ]*,")
});

static YAML_HEADER: LazyLock<Result<BytesRegex, regex::Error>> =
    LazyLock::new(|| BytesRegex::new(r"(?m-u)^[\t ]*(payload|rules)[\t ]*:"));

/// Trims leading and trailing Unicode whitespace bytes, matching Go's `bytes.TrimSpace`.
/// Invalid UTF-8 bytes at either boundary are treated as U+FFFD (non-whitespace) and stop trimming.
fn trim_space_bytes(mut bytes: &[u8]) -> &[u8] {
    while let Some(chunk) = bytes.utf8_chunks().next() {
        let valid = chunk.valid();
        let lead = valid.len() - valid.trim_start().len();
        if lead == 0 {
            break;
        }
        bytes = &bytes[lead..];
    }
    while let Some(chunk) = bytes.utf8_chunks().last() {
        if !chunk.invalid().is_empty() {
            break;
        }
        let valid = chunk.valid();
        let trail = valid.len() - valid.trim_end().len();
        if trail == 0 {
            break;
        }
        bytes = &bytes[..bytes.len() - trail];
    }
    bytes
}

/// Port of `ValidID` (`internal/ruleset/ruleset.go:38`).
pub fn valid_id(id: String) -> Result<bool, String> {
    let re = ID_PATTERN.as_ref().map_err(|e| e.to_string())?;
    Ok(re.is_match(&id))
}

/// Port of `ManagedName` (`internal/ruleset/ruleset.go:40`).
pub fn managed_name(id: String) -> Result<String, String> {
    let mut out = String::with_capacity(MANAGED_PREFIX.len() + id.len());
    out.push_str(MANAGED_PREFIX);
    out.push_str(&id);
    Ok(out)
}

/// Port of `IsManagedName` (`internal/ruleset/ruleset.go:42`).
pub fn is_managed_name(name: String) -> Result<bool, String> {
    Ok(name.starts_with(MANAGED_PREFIX))
}

/// Port of `HasNonPortableChild` (`internal/ruleset/ruleset.go:45`).
pub fn has_non_portable_child(line: String) -> Result<bool, String> {
    let re = NON_PORTABLE_CHILD.as_ref().map_err(|e| e.to_string())?;
    Ok(re.is_match(&line))
}

/// Port of `DetectFormat` (`internal/ruleset/ruleset.go:47`).
pub fn detect_format(data: Vec<i64>) -> Result<String, String> {
    let raw: Vec<u8> = data
        .into_iter()
        .map(|b| u8::try_from(b).map_err(|_| format!("byte out of range: {b}")))
        .collect::<Result<Vec<u8>, _>>()?;
    if raw.starts_with(&MRS_MAGIC) {
        return Ok("mrs".to_string());
    }
    let no_bom = raw.strip_prefix(&UTF8_BOM).unwrap_or(&raw);
    let trimmed = trim_space_bytes(no_bom);
    if trimmed.starts_with(b"{") {
        return Ok("yaml".to_string());
    }
    let re = YAML_HEADER.as_ref().map_err(|e| e.to_string())?;
    if re.is_match(trimmed) {
        return Ok("yaml".to_string());
    }
    Ok("text".to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bytes_arg(raw: &[u8]) -> Vec<i64> {
        raw.iter().map(|&b| i64::from(b)).collect()
    }

    #[test]
    fn valid_id_boundaries_and_chars() {
        assert_eq!(valid_id("cn-direct-1".into()), Ok(true));
        assert_eq!(valid_id("a".into()), Ok(true));
        assert_eq!(valid_id("0".into()), Ok(true));
        assert_eq!(valid_id(format!("a{}", "b".repeat(79))), Ok(true));
        assert_eq!(valid_id(format!("a{}", "b".repeat(80))), Ok(false));
        assert_eq!(valid_id(String::new()), Ok(false));
        assert_eq!(valid_id("-a".into()), Ok(false));
        assert_eq!(valid_id("Upper".into()), Ok(false));
        assert_eq!(valid_id("../escape".into()), Ok(false));
        assert_eq!(valid_id("a\n".into()), Ok(false));
    }

    #[test]
    fn managed_name_round_trip() {
        assert_eq!(
            managed_name("demo".into()),
            Ok("__arkclash_ruleset_demo".into())
        );
        assert_eq!(is_managed_name("__arkclash_ruleset_demo".into()), Ok(true));
        assert_eq!(is_managed_name("user-ruleset".into()), Ok(false));
        assert_eq!(is_managed_name("__arkclash_ruleset_".into()), Ok(true));
        assert_eq!(is_managed_name("__arkclash_ruleset".into()), Ok(false));
    }

    #[test]
    fn non_portable_child_whitespace_and_case() {
        assert_eq!(
            has_non_portable_child("((PROCESS-NAME,curl),(DOMAIN,example.test))".into()),
            Ok(true)
        );
        assert_eq!(has_non_portable_child("((RULE-SET,foo))".into()), Ok(true));
        assert_eq!(
            has_non_portable_child("((DOMAIN,example.test),(DST-PORT,443))".into()),
            Ok(false)
        );
        assert_eq!(
            has_non_portable_child("(process-path,/bin/sh)".into()),
            Ok(true)
        );
        assert_eq!(has_non_portable_child("(PROCESS-,x)".into()), Ok(false));
        assert_eq!(
            has_non_portable_child("(\x0bRULE-SET,foo)".into()),
            Ok(false)
        );
        assert_eq!(
            has_non_portable_child("(\u{00a0}RULE-SET,foo)".into()),
            Ok(false)
        );
        assert_eq!(
            has_non_portable_child("( \t\n\x0c\rRULE-SET\t,foo)".into()),
            Ok(true)
        );
    }

    #[test]
    fn detect_format_magic_bom_unicode_and_invalid_utf8() {
        assert_eq!(
            detect_format(bytes_arg(&[0x28, 0xb5, 0x2f, 0xfd, 0x01])),
            Ok("mrs".into())
        );
        assert_eq!(
            detect_format(bytes_arg(&[0x28, 0xb5, 0x2f])),
            Ok("text".into())
        );
        assert_eq!(
            detect_format(bytes_arg(b"\xef\xbb\xbf\x28\xb5\x2f\xfd")),
            Ok("text".into())
        );
        assert_eq!(
            detect_format(bytes_arg(b"\xef\xbb\xbf{}")),
            Ok("yaml".into())
        );
        assert_eq!(
            detect_format(bytes_arg(b"\xef\xbb\xbf\xef\xbb\xbf{}")),
            Ok("text".into())
        );
        assert_eq!(
            detect_format(bytes_arg(b" \xef\xbb\xbf{}")),
            Ok("text".into())
        );
        assert_eq!(
            detect_format(bytes_arg("\u{00a0}{}".as_bytes())),
            Ok("yaml".into())
        );
        assert_eq!(
            detect_format(bytes_arg(b"payload: [+.example.test]\n")),
            Ok("yaml".into())
        );
        assert_eq!(
            detect_format(bytes_arg(b"foo\rpayload: []\n")),
            Ok("text".into())
        );
        assert_eq!(
            detect_format(bytes_arg(b"\xff\xfe\npayload:")),
            Ok("yaml".into())
        );
        assert_eq!(detect_format(bytes_arg(b"\xff{")), Ok("text".into()));
        assert_eq!(
            detect_format(bytes_arg(b"# test\n192.0.2.1/24\n")),
            Ok("text".into())
        );
        assert!(detect_format(vec![0x128, 0x1b5, 0x12f, 0x1fd]).is_err());
        assert!(detect_format(vec![-1]).is_err());
        assert!(detect_format(vec![256]).is_err());
    }
}
