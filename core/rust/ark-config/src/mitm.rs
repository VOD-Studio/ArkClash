//! 托管 MITM 覆写设置合并与沙箱文件路径隔离，防止配置或模块越界读取应用敏感文件。

use std::collections::{BTreeMap, HashSet};
use std::path::{Component, Path};

use mahoro_core::config::{ValidatedModule, ValidatedModuleSource};
use mahoro_core::script::{ModuleWarning, ResolvedMitmBundle};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

pub const FILE_NAME: &str = "mitm-settings.json";
pub const INVALID: &str = "mitm_settings_invalid";
pub const INVALID_PATH: &str = "mitm_invalid_path";

const DEFAULT_MAX_ENTRIES: usize = 500;
const DEFAULT_MAX_MEMORY: usize = 32 * 1024 * 1024;
const DEFAULT_MAX_BODY_SIZE: usize = 256 * 1024;
const DEFAULT_MAX_WS_FRAMES: usize = 256;
const DEFAULT_HTTP_ENGINE_MAX_BODY: usize = 16 * 1024 * 1024;
const MAX_LIST_ITEMS: usize = 256;

#[derive(Clone, Deserialize, Serialize, PartialEq, Eq)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub struct MitmHttpEngineSettings {
    pub enabled: bool,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub hostname: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub ports: Vec<String>,
    pub max_body_size: usize,
}

impl Default for MitmHttpEngineSettings {
    fn default() -> Self {
        Self {
            enabled: false,
            hostname: Vec::new(),
            ports: Vec::new(),
            max_body_size: DEFAULT_HTTP_ENGINE_MAX_BODY,
        }
    }
}

#[derive(Clone, Deserialize, Serialize, PartialEq, Eq)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub struct MitmCaptureSettings {
    pub enabled: bool,
    pub recording: bool,
    pub max_entries: usize,
    pub max_memory: usize,
    pub max_body_size: usize,
    pub max_ws_frames: usize,
    pub include_plaintext: bool,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub hostname: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub redact_headers: Vec<String>,
}

impl Default for MitmCaptureSettings {
    fn default() -> Self {
        Self {
            enabled: true,
            recording: true,
            max_entries: DEFAULT_MAX_ENTRIES,
            max_memory: DEFAULT_MAX_MEMORY,
            max_body_size: DEFAULT_MAX_BODY_SIZE,
            max_ws_frames: DEFAULT_MAX_WS_FRAMES,
            include_plaintext: true,
            hostname: Vec::new(),
            redact_headers: vec!["authorization".into(), "cookie".into(), "set-cookie".into()],
        }
    }
}

#[derive(Clone, Default, Deserialize, Serialize, PartialEq, Eq)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub struct MitmManagedRewrite {
    pub id: String,
    pub name: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub tag: String,
    pub enabled: bool,
    pub url_match: String,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub method: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub status: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub content_type: Vec<String>,
    pub action: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub target: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub op: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub header: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub value: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pattern: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub regex: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub find: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub replacement: Option<String>,
}

#[derive(Clone, Deserialize, Serialize, PartialEq, Eq)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub struct MitmManagedMapLocal {
    pub id: String,
    pub name: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub tag: String,
    pub enabled: bool,
    pub url_match: String,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub method: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub body: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub body_base64: Option<String>,
    pub status: u16,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub content_type: Option<String>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub headers: BTreeMap<String, String>,
}

impl Default for MitmManagedMapLocal {
    fn default() -> Self {
        Self {
            id: String::new(),
            name: String::new(),
            tag: String::new(),
            enabled: true,
            url_match: String::new(),
            method: Vec::new(),
            path: None,
            body: None,
            body_base64: None,
            status: 200,
            content_type: None,
            headers: BTreeMap::new(),
        }
    }
}

#[derive(Clone, Default, Deserialize, Serialize, PartialEq, Eq)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub struct MitmManagedScript {
    pub name: String,
    #[serde(rename = "type")]
    pub script_type: String,
    pub enabled: bool,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub url_match: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cron: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub event: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub script_path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub code: Option<String>,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub argument: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub timeout_ms: Option<u64>,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub requires_body: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub binary_body_mode: bool,
}

#[derive(Clone, Default, Deserialize, Serialize, PartialEq, Eq)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub struct MitmManagedModule {
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    pub enabled: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub interval: Option<u64>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub arguments: BTreeMap<String, String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub format: Option<String>,
}

#[derive(Clone, Deserialize, Serialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct MitmPolicyMapping {
    pub profile: String,
    pub module: String,
    pub source: String,
    pub target: String,
}

/// UI 托管的 MITM 覆写设置，持久化在 `mitm-settings.json`。
/// `enabled = false` 时不修改配置文档，完全保留配置 YAML 自身声明。
#[derive(Clone, Deserialize, Serialize, PartialEq, Eq)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub struct MitmSettings {
    pub revision: String,
    pub enabled: bool,
    pub tls_enabled: bool,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub hostname: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub ports: Vec<String>,
    pub h2: bool,
    pub quic_downgrade: bool,
    pub skip_cert_verify: bool,
    pub auto_bypass_on_pinning: bool,
    pub http_engine: MitmHttpEngineSettings,
    pub capture: MitmCaptureSettings,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub rewrites: Vec<MitmManagedRewrite>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub map_locals: Vec<MitmManagedMapLocal>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub scripts: Vec<MitmManagedScript>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub modules: Vec<MitmManagedModule>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub policy_mappings: Vec<MitmPolicyMapping>,
}

impl Default for MitmSettings {
    fn default() -> Self {
        Self::initial()
    }
}

impl MitmSettings {
    pub fn initial() -> Self {
        Self {
            revision: "default".into(),
            enabled: false,
            tls_enabled: true,
            hostname: Vec::new(),
            ports: Vec::new(),
            h2: true,
            quic_downgrade: true,
            skip_cert_verify: false,
            auto_bypass_on_pinning: true,
            http_engine: MitmHttpEngineSettings::default(),
            capture: MitmCaptureSettings::default(),
            rewrites: Vec::new(),
            map_locals: Vec::new(),
            scripts: Vec::new(),
            modules: Vec::new(),
            policy_mappings: Vec::new(),
        }
    }

    pub fn validate(&self, home: &Path) -> Result<(), &'static str> {
        if self.revision.is_empty() || self.revision.len() > 80 {
            return Err(INVALID);
        }
        if !valid_string_list(&self.hostname, 512)
            || !valid_string_list(&self.ports, 32)
            || !valid_string_list(&self.http_engine.hostname, 512)
            || !valid_string_list(&self.http_engine.ports, 32)
            || !valid_string_list(&self.capture.hostname, 512)
            || !valid_string_list(&self.capture.redact_headers, 128)
        {
            return Err(INVALID);
        }
        if self.capture.max_entries == 0
            || self.capture.max_entries > 10_000
            || self.capture.max_memory < 1024 * 1024
            || self.capture.max_memory > 512 * 1024 * 1024
            || self.capture.max_body_size < 1024
            || self.capture.max_body_size > 32 * 1024 * 1024
            || self.capture.max_ws_frames > 4096
            || self.http_engine.max_body_size < 1024
            || self.http_engine.max_body_size > 64 * 1024 * 1024
        {
            return Err(INVALID);
        }
        if self.rewrites.len() > MAX_LIST_ITEMS
            || self.map_locals.len() > MAX_LIST_ITEMS
            || self.scripts.len() > MAX_LIST_ITEMS
            || self.modules.len() > MAX_LIST_ITEMS
            || self.policy_mappings.len() > MAX_LIST_ITEMS
        {
            return Err(INVALID);
        }
        let mut policies = HashSet::new();
        for m in &self.policy_mappings {
            if !crate::options::valid_profile_id(&m.profile)
                || !valid_token(&m.module, 1024)
                || !crate::rules::valid_target(&m.source)
                || !crate::rules::valid_target(&m.target)
                || !policies.insert((&m.profile, &m.module, &m.source))
            {
                return Err(INVALID);
            }
        }
        let mut seen_ids = HashSet::new();
        for rule in &self.rewrites {
            if !valid_token(&rule.id, 120)
                || !seen_ids.insert(rule.id.as_str())
                || rule.url_match.trim().is_empty()
                || rule.action.trim().is_empty()
            {
                return Err(INVALID);
            }
        }
        for rule in &self.map_locals {
            if !valid_token(&rule.id, 120)
                || !seen_ids.insert(rule.id.as_str())
                || rule.url_match.trim().is_empty()
                || rule.status < 100
                || rule.status > 599
            {
                return Err(INVALID);
            }
            if let Some(path) = rule.path.as_deref().filter(|s| !s.trim().is_empty())
                && !confined_in(home, path, &[&["mitm", "map-local"]], &[], true)
            {
                return Err(INVALID_PATH);
            }
        }
        let mut seen_scripts = HashSet::new();
        for script in &self.scripts {
            if !valid_token(&script.name, 120)
                || !seen_scripts.insert(script.name.as_str())
                || !matches!(
                    script.script_type.as_str(),
                    "http-request" | "http-response" | "cron" | "event"
                )
            {
                return Err(INVALID);
            }
            let has_path = script
                .script_path
                .as_deref()
                .is_some_and(|s| !s.trim().is_empty());
            let has_code = script.code.as_deref().is_some_and(|s| !s.trim().is_empty());
            if !has_path && !has_code {
                return Err(INVALID);
            }
            if let Some(path) = script
                .script_path
                .as_deref()
                .filter(|s| !s.trim().is_empty())
            {
                check_script_path(home, path)?;
            }
        }
        let mut seen_modules = HashSet::new();
        for module in &self.modules {
            if !valid_token(&module.name, 120) || !seen_modules.insert(module.name.as_str()) {
                return Err(INVALID);
            }
            let has_path = module.path.as_deref().is_some_and(|s| !s.trim().is_empty());
            let has_url = module.url.as_deref().is_some_and(|s| is_http_url(s.trim()));
            if has_path == has_url {
                return Err(INVALID);
            }
            if let Some(path) = module.path.as_deref().filter(|s| !s.trim().is_empty())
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
        Ok(())
    }
}

fn valid_token(text: &str, max_len: usize) -> bool {
    let trimmed = text.trim();
    !trimmed.is_empty() && trimmed.len() <= max_len && !trimmed.contains(['\0', '\r', '\n'])
}

fn valid_string_list(list: &[String], max_item_len: usize) -> bool {
    list.len() <= MAX_LIST_ITEMS && list.iter().all(|item| valid_token(item, max_item_len))
}

fn ensure_object<'a>(
    doc: &'a mut Map<String, Value>,
    key: &str,
) -> Result<&'a mut Map<String, Value>, &'static str> {
    let value = doc.entry(key).or_insert(Value::Null);
    if value.is_null() {
        *value = Value::Object(Map::new());
    }
    value.as_object_mut().ok_or(INVALID)
}

fn ensure_array<'a>(
    doc: &'a mut Map<String, Value>,
    key: &str,
) -> Result<&'a mut Vec<Value>, &'static str> {
    let value = doc.entry(key).or_insert(Value::Null);
    if value.is_null() {
        *value = Value::Array(Vec::new());
    }
    value.as_array_mut().ok_or(INVALID)
}

fn merge_unique_strings(section: &mut Map<String, Value>, key: &str, extra: &[String]) {
    if extra.is_empty() {
        return;
    }
    let mut merged: Vec<String> = section
        .get(key)
        .and_then(Value::as_array)
        .map(|arr| {
            arr.iter()
                .filter_map(Value::as_str)
                .map(str::to_owned)
                .collect()
        })
        .unwrap_or_default();
    for item in extra {
        let trimmed = item.trim();
        if !trimmed.is_empty() && !merged.iter().any(|existing| existing == trimmed) {
            merged.push(trimmed.to_owned());
        }
    }
    section.insert(key.into(), json!(merged));
}

fn rewrite_to_value(rule: &MitmManagedRewrite) -> Value {
    let mut obj = Map::new();
    obj.insert("id".into(), rule.id.clone().into());
    if !rule.name.trim().is_empty() {
        obj.insert("name".into(), rule.name.clone().into());
    }
    if !rule.tag.trim().is_empty() {
        obj.insert("tag".into(), rule.tag.clone().into());
    }
    obj.insert("enabled".into(), rule.enabled.into());
    obj.insert("match".into(), rule.url_match.clone().into());
    if !rule.method.is_empty() {
        obj.insert("method".into(), json!(rule.method));
    }
    if !rule.status.is_empty() {
        obj.insert("status".into(), json!(rule.status));
    }
    if !rule.content_type.is_empty() {
        obj.insert("content-type".into(), json!(rule.content_type));
    }
    obj.insert("action".into(), rule.action.clone().into());
    for (k, v) in [
        ("target", &rule.target),
        ("op", &rule.op),
        ("header", &rule.header),
        ("pattern", &rule.pattern),
        ("regex", &rule.regex),
        ("find", &rule.find),
    ] {
        if let Some(val) = v.as_deref().filter(|s| !s.is_empty()) {
            obj.insert(k.into(), val.into());
        }
    }
    // value 与 replacement 允许显式空串（例如清空请求头值或删除匹配正文片段）。
    if let Some(val) = &rule.value {
        obj.insert("value".into(), val.clone().into());
    }
    if let Some(rep) = &rule.replacement {
        obj.insert("replacement".into(), rep.clone().into());
    }
    Value::Object(obj)
}

fn map_local_to_value(rule: &MitmManagedMapLocal) -> Value {
    let mut obj = Map::new();
    obj.insert("id".into(), rule.id.clone().into());
    if !rule.name.trim().is_empty() {
        obj.insert("name".into(), rule.name.clone().into());
    }
    if !rule.tag.trim().is_empty() {
        obj.insert("tag".into(), rule.tag.clone().into());
    }
    obj.insert("enabled".into(), rule.enabled.into());
    obj.insert("match".into(), rule.url_match.clone().into());
    if !rule.method.is_empty() {
        obj.insert("method".into(), json!(rule.method));
    }
    if let Some(path) = rule.path.as_deref().filter(|s| !s.trim().is_empty()) {
        obj.insert("path".into(), path.into());
    }
    if let Some(body) = rule.body.as_deref() {
        obj.insert("body".into(), body.into());
    }
    if let Some(body_b64) = rule.body_base64.as_deref().filter(|s| !s.is_empty()) {
        obj.insert("body-base64".into(), body_b64.into());
    }
    obj.insert("status".into(), rule.status.into());
    if let Some(ct) = rule
        .content_type
        .as_deref()
        .filter(|s| !s.trim().is_empty())
    {
        obj.insert("content-type".into(), ct.into());
    }
    if !rule.headers.is_empty() {
        obj.insert("headers".into(), json!(rule.headers));
    }
    Value::Object(obj)
}

fn script_to_value(script: &MitmManagedScript) -> Value {
    let mut obj = Map::new();
    obj.insert("name".into(), script.name.clone().into());
    obj.insert("type".into(), script.script_type.clone().into());
    obj.insert("enabled".into(), script.enabled.into());
    if !script.url_match.trim().is_empty() {
        obj.insert("match".into(), script.url_match.clone().into());
    }
    if let Some(cron) = script.cron.as_deref().filter(|s| !s.trim().is_empty()) {
        obj.insert("cron".into(), cron.into());
    }
    if let Some(event) = script.event.as_deref().filter(|s| !s.trim().is_empty()) {
        obj.insert("event".into(), event.into());
    }
    if let Some(path) = script
        .script_path
        .as_deref()
        .filter(|s| !s.trim().is_empty())
    {
        obj.insert("script-path".into(), path.into());
    }
    if let Some(code) = script.code.as_deref().filter(|s| !s.trim().is_empty()) {
        obj.insert("code".into(), code.into());
    }
    if !script.argument.is_empty() {
        obj.insert("argument".into(), script.argument.clone().into());
    }
    if let Some(timeout) = script.timeout_ms {
        obj.insert("timeout-ms".into(), timeout.into());
    }
    if script.requires_body {
        obj.insert("requires-body".into(), true.into());
    }
    if script.binary_body_mode {
        obj.insert("binary-body-mode".into(), true.into());
    }
    Value::Object(obj)
}

fn module_to_value(module: &MitmManagedModule) -> Value {
    let mut obj = Map::new();
    obj.insert("name".into(), module.name.clone().into());
    obj.insert("enabled".into(), module.enabled.into());
    if let Some(path) = module.path.as_deref().filter(|s| !s.trim().is_empty()) {
        obj.insert("path".into(), path.into());
    }
    if let Some(url) = module.url.as_deref().filter(|s| !s.trim().is_empty()) {
        obj.insert("url".into(), url.into());
    }
    if let Some(interval) = module.interval {
        obj.insert("interval".into(), interval.into());
    }
    if !module.arguments.is_empty() {
        obj.insert("arguments".into(), json!(module.arguments));
    }
    if let Some(fmt) = module.format.as_deref().filter(|s| !s.trim().is_empty()) {
        obj.insert("format".into(), fmt.into());
    }
    Value::Object(obj)
}

/// 将 UI 托管的 `MitmSettings` 合并进主配置文档；随后由 `confine` 统一执行沙箱路径检查。
pub fn apply(
    doc: &mut Map<String, Value>,
    settings: &MitmSettings,
    home: &Path,
) -> Result<(), &'static str> {
    if !settings.enabled {
        return Ok(());
    }
    settings.validate(home)?;

    {
        let mitm = ensure_object(doc, "mitm")?;
        mitm.insert("enable".into(), settings.tls_enabled.into());
        merge_unique_strings(mitm, "hostname", &settings.hostname);
        if !settings.ports.is_empty() {
            mitm.insert("ports".into(), json!(settings.ports));
        }
        mitm.insert("h2".into(), settings.h2.into());
        mitm.insert("quic-downgrade".into(), settings.quic_downgrade.into());
        mitm.insert("skip-cert-verify".into(), settings.skip_cert_verify.into());
        mitm.insert(
            "auto-bypass-on-pinning".into(),
            settings.auto_bypass_on_pinning.into(),
        );
    }

    if settings.http_engine.enabled {
        let he = ensure_object(doc, "http-engine")?;
        he.insert("enable".into(), true.into());
        merge_unique_strings(he, "hostname", &settings.http_engine.hostname);
        if !settings.http_engine.ports.is_empty() {
            he.insert("ports".into(), json!(settings.http_engine.ports));
        }
        he.insert(
            "max-body-size".into(),
            settings.http_engine.max_body_size.into(),
        );
    }

    {
        let cap = ensure_object(doc, "capture")?;
        cap.insert("enable".into(), settings.capture.enabled.into());
        cap.insert("recording".into(), settings.capture.recording.into());
        cap.insert("max-entries".into(), settings.capture.max_entries.into());
        cap.insert("max-memory".into(), settings.capture.max_memory.into());
        cap.insert(
            "max-body-size".into(),
            settings.capture.max_body_size.into(),
        );
        cap.insert(
            "max-ws-frames".into(),
            settings.capture.max_ws_frames.into(),
        );
        cap.insert(
            "include-plaintext".into(),
            settings.capture.include_plaintext.into(),
        );
        merge_unique_strings(cap, "hostname", &settings.capture.hostname);
        merge_unique_strings(cap, "redact-headers", &settings.capture.redact_headers);
    }

    if !settings.rewrites.is_empty() {
        let list = ensure_array(doc, "rewrite")?;
        let managed_ids: HashSet<&str> = settings.rewrites.iter().map(|r| r.id.as_str()).collect();
        list.retain(|item| {
            item.get("id")
                .and_then(Value::as_str)
                .is_none_or(|id| !managed_ids.contains(id))
        });
        for rule in &settings.rewrites {
            list.push(rewrite_to_value(rule));
        }
    }

    if !settings.map_locals.is_empty() {
        let list = ensure_array(doc, "map-local")?;
        let managed_ids: HashSet<&str> =
            settings.map_locals.iter().map(|r| r.id.as_str()).collect();
        list.retain(|item| {
            item.get("id")
                .and_then(Value::as_str)
                .is_none_or(|id| !managed_ids.contains(id))
        });
        for rule in &settings.map_locals {
            list.push(map_local_to_value(rule));
        }
    }

    if !settings.scripts.is_empty() {
        let list = ensure_array(doc, "scripts")?;
        let managed_names: HashSet<&str> =
            settings.scripts.iter().map(|s| s.name.as_str()).collect();
        list.retain(|item| {
            item.get("name")
                .and_then(Value::as_str)
                .is_none_or(|name| !managed_names.contains(name))
        });
        for script in &settings.scripts {
            list.push(script_to_value(script));
        }
    }

    if !settings.modules.is_empty() {
        let list = ensure_array(doc, "modules")?;
        let managed_names: HashSet<&str> =
            settings.modules.iter().map(|m| m.name.as_str()).collect();
        list.retain(|item| {
            item.get("name")
                .and_then(Value::as_str)
                .is_none_or(|name| !managed_names.contains(name))
        });
        for module in &settings.modules {
            list.push(module_to_value(module));
        }
    }

    Ok(())
}

/// Mahoro 按模块顺序拼接路由规则，摘要中的数量是各模块的原始分界。
/// 在候选隧道上检查出口，不把无法使用的规则计入已装载数量。
pub fn resolve_module_rules(
    bundle: &mut ResolvedMitmBundle,
    options: &crate::options::StartOptions,
    available: impl Fn(&str) -> bool,
) {
    if bundle.rules.is_empty() {
        return;
    }
    let mappings: BTreeMap<_, _> = options
        .mitm
        .policy_mappings
        .iter()
        .filter(|m| options.mitm.enabled && m.profile == options.profile)
        .map(|m| ((m.module.as_str(), m.source.as_str()), m.target.as_str()))
        .collect();
    let mut lines = bundle.rules.iter_mut();
    for mut module in bundle.module_registry.summaries() {
        let count = module.rules;
        let mut missing = HashSet::new();
        for line in lines.by_ref().take(count) {
            let range = ark_ruleset::rule_target_range(line);
            let source = range.as_ref().map_or("", |r| &line[r.clone()]);
            // 只替换一次，不递归解析映射，也不把未知策略解释为 MATCH。
            let mapped = mappings.get(&(module.name.as_str(), source)).copied();
            let policy = mapped.unwrap_or(source);
            if !policy.is_empty() && available(policy) {
                if let (Some(range), Some(mapped)) = (range, mapped) {
                    line.replace_range(range, mapped);
                }
                continue;
            }
            // 同一策略可能被成千上万条规则引用；也要限制不可信模块产生的不同告警数。
            const LIMIT: usize = 32;
            if missing.len() <= LIMIT && !missing.contains(policy) {
                missing.insert(policy.to_owned());
                let (reason, directive) = if missing.len() > LIMIT {
                    ("more_unknown_rule_policies", "")
                } else if policy.is_empty() {
                    ("missing_rule_policy", "")
                } else {
                    ("unknown_rule_policy", policy)
                };
                module.warnings.push(ModuleWarning {
                    module: module.name.clone(),
                    line: 0,
                    directive: directive.into(),
                    reason: reason.into(),
                });
            }
            module.rules -= 1;
            line.clear();
        }
        if module.rules != count {
            bundle.module_registry.replace_entry(module);
        }
    }
    bundle.rules.retain(|line| !line.is_empty());
}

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
