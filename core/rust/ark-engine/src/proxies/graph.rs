use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::{Arc, Weak};

use ark_ctrl::ApiError;
use http::StatusCode;
use mahoro_common::metadata::Metadata;
use mahoro_outbound::adapter::{ProxyAdapter, ProxyInfo, ProxyType, UrlHistory};
use mahoro_outbound::group::DEFAULT_TEST_URL;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use super::{Node, Proxies, View, active, bad_request, builtin, conflict, selectable};

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct ProxyDefinitionRequest {
    pub boot_id: String,
    pub config_revision: u64,
    pub id: String,
    pub group: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ProxyDefinitionResponse {
    pub boot_id: String,
    pub config_revision: u64,
    pub id: String,
    pub name: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub provider: String,
    pub definition: Map<String, Value>,
}

#[derive(Serialize)]
pub struct ProxyReference {
    pub id: String,
    pub name: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub provider: String,
    pub selectable: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WireNode {
    #[serde(flatten)]
    pub info: ProxyInfo,
    pub extra: BTreeMap<String, UrlHistory>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub test_url: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fixed: Option<String>,
    #[serde(rename = "provider-name")]
    pub provider_name: String,
    #[serde(rename = "dialer-proxy")]
    pub dialer_proxy: String,
}

impl WireNode {
    fn capture(node: &dyn ProxyAdapter) -> Self {
        let mut info = node.info();
        let test_url = info.all.as_ref().map(|_| {
            let url = node.test_url().unwrap_or_default();
            match info.proxy_type {
                ProxyType::Selector if url == DEFAULT_TEST_URL => "",
                ProxyType::Selector => url,
                _ if url.is_empty() => DEFAULT_TEST_URL,
                _ => url,
            }
            .to_owned()
        });
        if info.all.is_some() {
            // Selector 的 info 可能带有子节点历史；这里展示组自身的手动测速。
            info.history = node.delay_history();
            info.alive = node.delay_store().is_none_or(|store| store.alive());
        }
        Self {
            info,
            extra: node
                .delay_store()
                .map(|store| store.url_history())
                .unwrap_or_default(),
            test_url,
            fixed: node.fixed(),
            provider_name: node.provider_name().into(),
            dialer_proxy: node.dialer_proxy().unwrap_or_default().into(),
        }
    }
}

// 界面按 JSON 对象的遍历顺序计算结构修订，不能让哈希表的随机顺序改变修订。
#[derive(Default, Serialize)]
pub struct ProxySnapshot {
    pub groups: Vec<String>,
    pub proxies: BTreeMap<String, ProxyReference>,
    pub nodes: BTreeMap<String, WireNode>,
    pub members: BTreeMap<String, Vec<ProxyReference>>,
    pub actual: BTreeMap<String, String>,
    pub retired: BTreeMap<String, bool>,
}

#[derive(Default)]
pub(super) struct Identities {
    boot_id: String,
    revision: u64,
    nodes: HashMap<String, Weak<dyn ProxyAdapter>>,
}

impl Identities {
    fn current(&self, view: &View) -> bool {
        self.revision == view.status.config_revision && self.boot_id == view.status.boot_id
    }

    pub(super) fn retire(&mut self, view: &View) {
        if !self.nodes.is_empty() && (!view.status.running || !self.current(view)) {
            *self = Self::default();
        }
    }

    fn register(&mut self, node: &Node) -> String {
        // 热切换可以复用同一个 Tailscale 设备；单独使用设备的 UUID 会让旧请求穿过换代。
        let id = format!("{}.{}.{}", self.boot_id, self.revision, node.id().simple());
        if !self.nodes.contains_key(&id) {
            self.nodes.insert(id.clone(), Arc::downgrade(node));
        }
        id
    }
}

impl Proxies {
    pub fn snapshot(&self, view: &View) -> Result<ProxySnapshot, ApiError> {
        active(view)?;
        let mut result = ProxySnapshot::default();
        let mut providers = HashMap::new();
        for (name, source) in view.tunnel.proxy_providers() {
            for node in source.snapshot().proxies.iter() {
                let prior = providers.entry(node.id()).or_insert(name.as_str());
                if name.as_str() < *prior {
                    *prior = name;
                }
                // default 保留声明顺序，不受组依赖排序或自定义 GLOBAL 子集影响。
                if name == "default" && node.members().is_some() {
                    result.groups.push(node.name().to_owned());
                }
            }
        }
        let proxies = view.tunnel.proxies_snapshot();
        let mut ids = Identities {
            boot_id: view.status.boot_id.clone(),
            revision: view.status.config_revision,
            nodes: HashMap::with_capacity(providers.len() + proxies.len()),
        };
        let mut reference = |node: &Node| {
            let id = ids.register(node);
            if !result.nodes.contains_key(&id) {
                result
                    .nodes
                    .insert(id.clone(), WireNode::capture(node.as_ref()));
            }
            ProxyReference {
                id,
                name: node.name().into(),
                provider: providers
                    .get(&node.id())
                    .copied()
                    .unwrap_or_default()
                    .into(),
                selectable: true,
            }
        };
        for (name, proxy) in &proxies {
            result.proxies.insert(name.clone(), reference(proxy));
            let Some(nodes) = proxy.members() else {
                continue;
            };
            let mut seen = HashSet::with_capacity(nodes.len());
            let mut counts = HashMap::with_capacity(nodes.len());
            let mut members = Vec::with_capacity(nodes.len());
            for node in nodes.iter().filter(|node| seen.insert(node.id())) {
                *counts.entry(node.name()).or_insert(0usize) += 1;
                members.push(reference(node));
            }
            for member in &mut members {
                // 测速和导出按实例定位，选组却只接受名称，重名实例都不能声称可选。
                member.selectable = counts[member.name.as_str()] == 1;
            }
            result.members.insert(name.clone(), members);
        }
        if result.members.contains_key("GLOBAL") && !result.groups.iter().any(|g| g == "GLOBAL") {
            result.groups.insert(0, "GLOBAL".into());
        }
        let meta = Metadata::default();
        for (name, group) in proxies {
            if !selectable(group.proxy_type()) {
                continue;
            }
            let Some(actual) = group.unwrap_member(&meta) else {
                continue;
            };
            let id = ids.register(&actual);
            // URLTest 的缓存里可能仍是已被替换的旧实例，不能用同名新节点展示其历史。
            if !result.nodes.contains_key(&id) {
                if !providers.contains_key(&actual.id()) {
                    result.retired.insert(id.clone(), true);
                }
                result
                    .nodes
                    .insert(id.clone(), WireNode::capture(actual.as_ref()));
            }
            if let Some(node) = result.nodes.get_mut(&result.proxies[&name].id) {
                node.info.now = Some(actual.name().into());
            }
            result.actual.insert(name, id);
        }
        let mut current = self.identities.lock();
        active(view)?;
        *current = ids;
        Ok(result)
    }

    pub(super) fn actual_id(&self, view: &View, node: &Node) -> String {
        let mut ids = self.identities.lock();
        if !ids.current(view) {
            *ids = Identities {
                boot_id: view.status.boot_id.clone(),
                revision: view.status.config_revision,
                ..Default::default()
            };
        }
        ids.register(node)
    }

    pub(super) fn member(&self, view: &View, id: &str, group: &str) -> Option<Node> {
        let node = {
            let ids = self.identities.lock();
            if !ids.current(view) || view.cancel.is_cancelled() {
                return None;
            }
            ids.nodes.get(id)?.upgrade()?
        };
        let present = |candidate: &Node| Arc::ptr_eq(candidate, &node);
        let current = if group.is_empty() {
            view.tunnel
                .get_proxy(node.name())
                .as_ref()
                .is_some_and(present)
                || view
                    .tunnel
                    .proxy_providers()
                    .values()
                    .any(|p| p.snapshot().proxies.iter().any(present))
        } else {
            view.tunnel.get_proxy(group)?.members()?.iter().any(present)
        };
        current.then_some(node)
    }

    pub(super) fn lookup(
        &self,
        view: &View,
        req: &ProxyDefinitionRequest,
    ) -> Result<Node, ApiError> {
        if req.boot_id.is_empty() || req.config_revision == 0 || req.id.is_empty() {
            return Err(bad_request("proxy_invalid_request"));
        }
        active(view)?;
        if req.boot_id != view.status.boot_id || req.config_revision != view.status.config_revision
        {
            return Err(conflict("proxy_stale_config"));
        }
        self.member(view, &req.id, &req.group)
            .ok_or_else(|| ApiError::new(StatusCode::NOT_FOUND, "proxy_not_found"))
    }

    pub fn definition(
        &self,
        view: &View,
        req: ProxyDefinitionRequest,
    ) -> Result<ProxyDefinitionResponse, ApiError> {
        let node = self.lookup(view, &req)?;
        let unavailable = || bad_request("proxy_not_exportable");
        if builtin(node.proxy_type()) || node.members().is_some() {
            return Err(unavailable());
        }
        let mut definition: Map<String, Value> =
            serde_json::from_slice(node.raw_definition().ok_or_else(unavailable)?)
                .map_err(|_| unavailable())?;
        if definition.is_empty() {
            return Err(unavailable());
        }
        if definition
            .get("name")
            .and_then(Value::as_str)
            .is_none_or(str::is_empty)
        {
            definition.insert("name".into(), node.name().into());
        }
        let provider = if node.provider_name().is_empty() {
            view.tunnel
                .proxy_providers()
                .values()
                .filter(|p| {
                    p.vehicle_type() != "Compatible"
                        && p.snapshot()
                            .proxies
                            .iter()
                            .any(|candidate| Arc::ptr_eq(candidate, &node))
                })
                .map(|p| p.name())
                .min()
                .unwrap_or_default()
        } else {
            node.provider_name()
        };
        Ok(ProxyDefinitionResponse {
            boot_id: req.boot_id,
            config_revision: req.config_revision,
            id: req.id,
            name: node.name().into(),
            provider: provider.into(),
            definition,
        })
    }
}
