use std::collections::{BTreeMap, VecDeque};
use std::fs;
use std::io::{ErrorKind, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;

use ark_config::options::{StartOptions, check_profile_path, valid_profile_id};
use ark_ctrl::ApiError;
use http::StatusCode;
use mahoro_common::metadata::Metadata;
use mahoro_core::tunnel::Tunnel;
use mahoro_outbound::adapter::ProxyType;
use serde::{Deserialize, Serialize};
use tempfile::{Builder, TempPath};

use super::{Node, Proxies, View, conflict, selectable};

const READ_FAILED: &str = "selection_read_failed";
const PERSIST_FAILED: &str = "selection_persist_failed";
const INCONSISTENT: &str = "selection_inconsistent";
const UNAVAILABLE: &str = "selection_node_unavailable";

type Selected = BTreeMap<String, String>;
pub(super) type Operations = VecDeque<(SelectionRequest, SelectionResult)>;

#[derive(Clone, Default, Deserialize, PartialEq, Eq)]
#[serde(default, rename_all = "camelCase")]
pub struct SelectionRequest {
    pub profile: String,
    pub group: String,
    pub name: String,
    pub node_id: String,
    pub clear_pin: bool,
    pub close_connections: bool,
    pub operation_id: String,
    pub expected_boot_id: String,
    pub expected_revision: u64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SelectionResult {
    pub changed: bool,
    pub selected: String,
    pub selected_id: String,
    pub pinned: String,
    pub cleanup_failed: bool,
}

#[derive(Serialize)]
pub struct SelectionsResponse {
    pub profile: String,
    pub selected: Selected,
}

fn selection_path(options: &StartOptions) -> Result<PathBuf, &'static str> {
    if !valid_profile_id(&options.profile) {
        return Err(READ_FAILED);
    }
    let path = options
        .home_dir
        .join("profiles")
        .join(format!("{}.selected.json", options.profile));
    check_profile_path(&options.home_dir, &path).map_err(|_| READ_FAILED)?;
    Ok(path)
}

fn read(path: &Path) -> Result<Selected, &'static str> {
    match fs::read(path) {
        Ok(bytes) => serde_json::from_slice(&bytes).map_err(|_| READ_FAILED),
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(Selected::new()),
        Err(_) => Err(READ_FAILED),
    }
}

fn stage(path: &Path, selected: &Selected) -> Result<TempPath, &'static str> {
    let mut file = Builder::new()
        .prefix(".selected-")
        .suffix(".tmp")
        .tempfile_in(path.parent().ok_or(PERSIST_FAILED)?)
        .map_err(|_| PERSIST_FAILED)?;
    let mut bytes = serde_json::to_vec(selected).map_err(|_| PERSIST_FAILED)?;
    bytes.push(b'\n');
    file.write_all(&bytes)
        .and_then(|_| file.as_file().sync_all())
        .map_err(|_| PERSIST_FAILED)?;
    Ok(file.into_temp_path())
}

impl SelectionRequest {
    fn group(&self, view: &View) -> Result<Node, &'static str> {
        let status = &view.status;
        if !status.running || status.profile.is_empty() || self.profile != status.profile {
            return Err("selection_profile_changed");
        }
        if self.operation_id.is_empty()
            || self.operation_id.len() > 96
            || self.group.is_empty()
            || self.group.len() > 1024
            || self.name.len() > 1024
        {
            return Err("invalid_selection");
        }
        if self.expected_boot_id != status.boot_id
            || self.expected_revision != status.config_revision
            || view.cancel.is_cancelled()
        {
            return Err("selection_revision_changed");
        }
        let group = view
            .tunnel
            .get_proxy(&self.group)
            .filter(|group| selectable(group.proxy_type()))
            .ok_or("selection_group_not_selectable")?;
        if self.clear_pin && group.proxy_type() == ProxyType::Selector
            || !self.clear_pin && self.name.is_empty()
        {
            return Err("invalid_selection");
        }
        Ok(group)
    }

    fn check(&self, proxies: &Proxies, view: &View, group: &Node) -> Result<(), &'static str> {
        if self.clear_pin {
            return Ok(());
        }
        let node = proxies
            .member(view, &self.node_id, &self.group)
            .filter(|node| node.name() == self.name)
            .ok_or(UNAVAILABLE)?;
        if group
            .members()
            .ok_or(UNAVAILABLE)?
            .iter()
            .any(|other| other.name() == self.name && !Arc::ptr_eq(other, &node))
        {
            return Err("selection_node_not_addressable");
        }
        Ok(())
    }
}

impl Proxies {
    /// 在开放转发之前调用。尚无缓存的远端成员也要恢复名称，不能改选当前占位出口。
    pub fn restore(tunnel: &Tunnel, options: &StartOptions) -> Result<(), &'static str> {
        if options.profile.is_empty() {
            return Ok(());
        }
        for (name, target) in read(&selection_path(options)?)? {
            if let Some(group) = tunnel
                .get_proxy(&name)
                .filter(|g| selectable(g.proxy_type()))
            {
                group.restore_selection(&target).map_err(|_| INCONSISTENT)?;
            }
        }
        Ok(())
    }

    pub async fn selections(&self, view: &View) -> Result<SelectionsResponse, ApiError> {
        let changed = || conflict("selection_profile_changed");
        if !view.status.running || view.status.profile.is_empty() || view.cancel.is_cancelled() {
            return Err(changed());
        }
        let options = view.options.clone();
        let selected = tokio::task::spawn_blocking(move || read(&selection_path(&options)?))
            .await
            .unwrap_or(Err(READ_FAILED))
            .map_err(|e| ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, e))?;
        if view.cancel.is_cancelled() {
            return Err(changed());
        }
        Ok(SelectionsResponse {
            profile: view.status.profile.clone(),
            selected,
        })
    }

    /// 面板只提供名称。必须先把名称解析为唯一实例，之后仍按普通选择事务重核成员资格。
    pub fn panel_request(
        &self,
        view: &View,
        group: &str,
        name: Option<String>,
        operation_id: String,
    ) -> Result<SelectionRequest, ApiError> {
        let mut req = SelectionRequest {
            profile: view.status.profile.clone(),
            group: group.into(),
            clear_pin: name.is_none(),
            name: name.unwrap_or_default(),
            node_id: String::new(),
            operation_id,
            close_connections: true,
            expected_boot_id: view.status.boot_id.clone(),
            expected_revision: view.status.config_revision,
        };
        let adapter = req.group(view).map_err(conflict)?;
        if !req.clear_pin {
            let members = adapter.members().ok_or_else(|| conflict(UNAVAILABLE))?;
            let member = members
                .iter()
                .find(|p| p.name() == req.name)
                .ok_or_else(|| conflict(UNAVAILABLE))?;
            if members
                .iter()
                .any(|p| p.name() == req.name && !Arc::ptr_eq(p, member))
            {
                return Err(conflict(UNAVAILABLE));
            }
            req.node_id = self.actual_id(view, member);
        }
        Ok(req)
    }

    /// 父层持有生命周期、跨进程存储锁，在阻塞线程完成整个事务。第二项指示是否发布运行修订，
    /// 幂等重放不发布；即使事务失败，成员退休或回滚不完整时也要让客户端重新取快照。
    pub fn select(
        &self,
        view: &View,
        request: SelectionRequest,
    ) -> (Result<SelectionResult, ApiError>, bool) {
        let mut publish = false;
        let result = self.commit(view, request, &mut publish).map_err(conflict);
        (result, publish)
    }

    fn commit(
        &self,
        view: &View,
        req: SelectionRequest,
        publish: &mut bool,
    ) -> Result<SelectionResult, &'static str> {
        let group = req.group(view)?;
        req.check(self, view, &group)?;
        if let Some((prior, result)) = self
            .operations
            .lock()
            .iter()
            .find(|(prior, _)| prior.operation_id == req.operation_id)
        {
            return if prior == &req {
                Ok(result.clone())
            } else {
                Err("selection_operation_conflict")
            };
        }
        let path = selection_path(&view.options)?;
        let mut selected = read(&path)?;
        let manual = group.proxy_type() == ProxyType::Selector;
        let prior_pin = selected.remove(&req.group);
        let previous = if manual {
            group.now().ok_or(UNAVAILABLE)?
        } else {
            prior_pin.clone().unwrap_or_default()
        };
        let target = if req.clear_pin { "" } else { &req.name };
        let changed = previous != target;
        let persist = prior_pin.as_deref().unwrap_or_default() != target;
        if !target.is_empty() {
            selected.insert(req.group.clone(), target.to_owned());
        }
        // 先完成临时文件同步，缩短新出口已生效但旧选择仍在磁盘上的窗口。
        let staged = persist.then(|| stage(&path, &selected)).transpose()?;
        req.check(self, view, &group)?;
        if changed {
            group.select(target).map_err(|_| UNAVAILABLE)?;
        }
        let rollback = || {
            if changed {
                group
                    .restore_selection(&previous)
                    .map_err(|_| INCONSISTENT)?;
                if manual && group.now().as_deref() != Some(previous.as_str()) {
                    return Err(INCONSISTENT);
                }
            }
            Ok(())
        };
        // provider 的后台替换不持有生命周期锁，Set 与 rename 之后都要重核实例。
        if let Err(error) = req.check(self, view, &group) {
            *publish = true;
            rollback()?;
            return Err(error);
        }
        if let Some(file) = staged
            && file.persist(&path).is_err()
        {
            if rollback().is_err() {
                *publish = true;
                return Err(INCONSISTENT);
            }
            return Err(PERSIST_FAILED);
        }
        if let Err(error) = req.check(self, view, &group) {
            *publish = true;
            let restored = rollback();
            if persist {
                if let Some(pin) = prior_pin {
                    selected.insert(req.group.clone(), pin);
                } else {
                    selected.remove(&req.group);
                }
                stage(&path, &selected)
                    .map_err(|_| INCONSISTENT)?
                    .persist(&path)
                    .map_err(|_| INCONSISTENT)?;
            }
            restored?;
            return Err(error);
        }
        *publish = changed;
        let actual = group
            .unwrap_member(&Metadata::default())
            .ok_or(INCONSISTENT)?;
        let result = SelectionResult {
            changed,
            selected: actual.name().into(),
            selected_id: self.actual_id(view, &actual),
            pinned: if manual {
                String::new()
            } else {
                target.to_owned()
            },
            // Mahoro 的 close_all 逐项投递取消信号，没有可失败的逐连接系统调用。
            cleanup_failed: false,
        };
        if changed {
            if view
                .options
                .general
                .close_connections
                .unwrap_or(req.close_connections)
            {
                view.tunnel.stats().close_all();
            } else {
                view.tunnel.resolver().reset_connections();
            }
        }
        let mut ops = self.operations.lock();
        if ops.len() == 128 {
            ops.pop_front();
        }
        ops.push_back((req, result.clone()));
        Ok(result)
    }
}
