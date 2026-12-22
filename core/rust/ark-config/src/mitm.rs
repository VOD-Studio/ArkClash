//! 限制配置中的 MITM 证书、Map Local、脚本与模块文件路径，防止越界读取应用沙箱敏感文件。

use std::path::{Component, Path};

use mahoro_core::config::{ValidatedModule, ValidatedModuleSource};
use serde_json::{Map, Value};

pub const INVALID_PATH: &str = "mitm_invalid_path";

fn is_inline_pem(value: &str) -> bool {
    value
        .lines()
        .any(|line| line.trim_start().starts_with("-----BEGIN "))
}

fn is_inline_p12(home: &Path, value: &str) -> bool {
    let trimmed = value.trim();
    if trimmed.starts_with("base64:") {
        return true;
    }
    if trimmed.contains(['/', '\\', '\0']) {
        return false;
    }
    let lower = trimmed.to_ascii_lowercase();
    if lower.ends_with(".p12") || lower.ends_with(".pfx") {
        return false;
    }
    // 若与根目录已有文件同名，P12Source 会按路径读取，此时必须走目录隔离校验。
    if !home.as_os_str().is_empty() && home.join(trimmed).exists() {
        return false;
    }
    let cleaned: Vec<u8> = trimmed
        .bytes()
        .filter(|b| !b.is_ascii_whitespace())
        .collect();
    if cleaned.len() < 32 || !cleaned.len().is_multiple_of(4) {
        return false;
    }
    // DER ASN.1 SEQUENCE 首字节为 0x30，对应标准 base64 前两位 M[A-P]。
    matches!(cleaned.first(), Some(b'M'))
        && matches!(cleaned.get(1), Some(b'A'..=b'P'))
        && cleaned
            .iter()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'/' | b'='))
}

fn is_http_url(value: &str) -> bool {
    value.starts_with("http://") || value.starts_with("https://")
}

/// 将路径约束在 `home` 内的指定子目录或单文件白名单，拒绝 `..`、反斜杠与任何符号链接组件。
fn confined_in(
    home: &Path,
    raw: &str,
    allowed_roots: &[&[&str]],
    allowed_files: &[&str],
    allow_root_itself: bool,
) -> bool {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.contains(['\\', '\0']) || home.as_os_str().is_empty() {
        return false;
    }
    let path = Path::new(trimmed);
    let relative = if path.is_absolute() {
        let Ok(stripped) = path.strip_prefix(home) else {
            return false;
        };
        stripped
    } else {
        path
    };
    let mut parts = Vec::new();
    let mut current = home.to_path_buf();
    for component in relative.components() {
        match component {
            Component::CurDir => (),
            Component::Normal(name) => {
                let Some(text) = name.to_str() else {
                    return false;
                };
                current.push(name);
                if current
                    .symlink_metadata()
                    .is_ok_and(|meta| meta.file_type().is_symlink())
                {
                    return false;
                }
                parts.push(text);
            }
            _ => return false,
        }
    }
    if parts.is_empty() {
        return false;
    }
    if parts.len() == 1 && allowed_files.contains(&parts[0]) {
        return true;
    }
    allowed_roots.iter().any(|root| {
        parts.starts_with(root)
            && if allow_root_itself {
                parts.len() >= root.len()
            } else {
                parts.len() > root.len()
            }
    })
}

/// 校验脚本本地路径必须落在 `mitm/scripts/` 或 `scripts/` 内；HTTP(S) 地址直接放行。
pub fn check_script_path(home: &Path, value: &str) -> Result<(), &'static str> {
    let trimmed = value.trim();
    if trimmed.is_empty() || is_http_url(trimmed) {
        return Ok(());
    }
    if confined_in(
        home,
        trimmed,
        &[&["mitm", "scripts"], &["scripts"]],
        &[],
        false,
    ) {
        Ok(())
    } else {
        Err(INVALID_PATH)
    }
}

/// 校验主配置中的 `mitm`、`map-local`、`scripts` 与 `modules` 本地文件路径均不越出隔离目录。
pub fn confine(doc: &Map<String, Value>, home: &Path) -> Result<(), &'static str> {
    if let Some(mitm) = doc.get("mitm").and_then(Value::as_object) {
        if let Some(cert) = mitm
            .get("ca-cert")
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
            && !is_inline_pem(cert)
            && !confined_in(home, cert, &[&["mitm"]], &["mitm-ca.crt"], false)
        {
            return Err(INVALID_PATH);
        }
        if let Some(key) = mitm
            .get("ca-key")
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
            && !is_inline_pem(key)
            && !confined_in(home, key, &[&["mitm"]], &["mitm-ca.key"], false)
        {
            return Err(INVALID_PATH);
        }
        if let Some(p12) = mitm
            .get("ca-p12")
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
            && !is_inline_p12(home, p12)
            && !confined_in(home, p12, &[&["mitm"]], &[], false)
        {
            return Err(INVALID_PATH);
        }
    }

    if let Some(rules) = doc.get("map-local").and_then(Value::as_array) {
        for rule in rules {
            if let Some(path) = rule
                .get("path")
                .and_then(Value::as_str)
                .filter(|s| !s.trim().is_empty())
                && !confined_in(home, path, &[&["mitm", "map-local"]], &[], true)
            {
                return Err(INVALID_PATH);
            }
        }
    }

    if let Some(scripts) = doc.get("scripts").and_then(Value::as_array) {
        for script in scripts {
            if let Some(path) = script
                .get("script-path")
                .and_then(Value::as_str)
                .filter(|s| !s.trim().is_empty())
            {
                check_script_path(home, path)?;
            }
        }
    }

    if let Some(modules) = doc.get("modules").and_then(Value::as_array) {
        for module in modules {
            if let Some(path) = module
                .get("path")
                .and_then(Value::as_str)
                .filter(|s| !s.trim().is_empty())
                && !confined_in(
                    home,
                    path,
                    &[&["mitm", "modules"], &["modules"]],
                    &[],
                    false,
                )
            {
                return Err(INVALID_PATH);
            }
        }
    }

    Ok(())
}

/// 校验本地编译后的第三方模块所引用的 `script-path` 不越界读取应用沙箱其他文件。
pub fn check_validated_modules(
    home: &Path,
    modules: &[ValidatedModule],
) -> Result<(), &'static str> {
    for module in modules {
        if let ValidatedModuleSource::Local { compiled, .. } = &module.source {
            for script in &compiled.scripts {
                if let Some(path) = script.script_path.as_deref() {
                    check_script_path(home, path)?;
                }
            }
        }
    }
    Ok(())
}
