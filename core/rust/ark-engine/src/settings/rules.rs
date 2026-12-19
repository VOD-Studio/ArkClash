use std::{
    collections::{HashMap, HashSet},
    path::Path,
    sync::Arc,
};

use ark_backup_core::store;
use ark_config::{
    SettingsRequest,
    options::{ProfileList, StartOptions},
    rules::{self, ProfileRules, Rule},
    rulesets::{PreparedRuleSets, RuleSetCatalog, RuleSetRequest},
};
use ark_ctrl::ApiError;
use ark_ruletunnel::RuleTransport;
use http::StatusCode;
use serde::Deserialize;

use super::{CONFLICT, Staged, blocking, commit_error, current, error, profile_change};
use crate::Engine;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AddedRulesUpdate {
    pub revision: String,
    pub rules: Vec<Rule>,
    // 旧客户端只改全局规则时省略 profiles，显式空数组才清除全部配置级草稿。
    pub profiles: Option<Vec<ProfileRules>>,
}

fn editable_profiles(home: &Path) -> Result<Option<HashSet<String>>, &'static str> {
    Ok(ProfileList::read(home)?.map(|list| {
        list.profiles
            .into_iter()
            .filter(|p| p.kind != "custom")
            .map(|p| p.id)
            .collect()
    }))
}

fn normalize_profiles(
    old: &StartOptions,
    profiles: &mut Vec<ProfileRules>,
    globals: &HashSet<&str>,
) -> Result<(), &'static str> {
    if profiles.is_empty() {
        return Ok(());
    }
    let previous: HashMap<_, _> = old
        .added_rules
        .profiles
        .iter()
        .map(|p| (&p.profile, p))
        .collect();
    if let Some(editable) = editable_profiles(&old.home_dir)? {
        for entry in profiles.iter() {
            if !editable.contains(&entry.profile)
                && previous
                    .get(&entry.profile)
                    .is_none_or(|p| p.revision != entry.revision)
            {
                return Err(CONFLICT);
            }
        }
        profiles.retain(|p| editable.contains(&p.profile));
    }
    for entry in profiles {
        entry.disabled.retain(|id| globals.contains(id.as_str()));
        let prior = previous.get(&entry.profile).copied();
        if let Some(prior) = prior
            && entry.revision == prior.revision
            && (entry.rules != prior.rules
                || entry.match_target != prior.match_target
                || entry.exit_targets != prior.exit_targets
                || !entry.disabled.iter().eq(prior
                    .disabled
                    .iter()
                    .filter(|id| globals.contains(id.as_str()))))
        {
            return Err(CONFLICT);
        }
        rules::validate_changes(
            &entry.rules,
            prior.map_or(&[], |p| p.rules.as_slice()),
            &old.rule_sets,
        )?;
    }
    Ok(())
}

fn prepare_rules(
    old: &StartOptions,
    update: AddedRulesUpdate,
) -> Result<(StartOptions, Staged, bool), &'static str> {
    let mut next = old.clone();
    let added = &mut next.added_rules;
    added.revision = update.revision;
    added.rules = update.rules;
    if let Some(profiles) = update.profiles {
        added.profiles = profiles;
    }
    added.validate()?;
    let globals: HashSet<_> = added.rules.iter().map(|r| r.id.as_str()).collect();
    normalize_profiles(old, &mut added.profiles, &globals)?;
    rules::validate_changes(&added.rules, &old.added_rules.rules, &old.rule_sets)?;
    // 已应用的配置级规则与文件中的草稿各自演进；删掉全局规则时两边都要清除失效引用。
    if let Some(active) = &mut next.profile_rules {
        active.disabled.retain(|id| globals.contains(id.as_str()));
    }
    let reload = !old.profile.is_empty()
        && !old.custom_rules
        && old.added_rules.rules != added.rules
        && old.added_rules.effective(old.profile_rules.as_ref())
            != added.effective(next.profile_rules.as_ref());
    let staged = Staged::new(store::data_path(&old.home_dir, rules::FILE_NAME), added)?;
    Ok((next, staged, reload))
}

fn check_delete(current: &StartOptions, prepared: &PreparedRuleSets) -> Result<(), &'static str> {
    let saved = &current.added_rules;
    let active = current
        .profile_rules
        .iter()
        .filter(|_| !current.profile.is_empty() && !current.custom_rules);
    prepared.check_delete(saved.rules.iter().chain(active.flat_map(|p| &p.rules)))?;
    if !saved.profiles.is_empty() {
        let editable = editable_profiles(&current.home_dir)?;
        prepared.check_delete(
            saved
                .profiles
                .iter()
                .filter(|p| editable.as_ref().is_none_or(|ids| ids.contains(&p.profile)))
                .flat_map(|p| &p.rules),
        )?;
    }
    Ok(())
}

fn rules_commit_error(err: ApiError) -> ApiError {
    error(match commit_error(err) {
        super::IO => super::IO,
        super::LISTEN => super::LISTEN,
        CONFLICT => CONFLICT,
        _ => super::APPLY,
    })
}

fn rule_set_error(code: &'static str) -> ApiError {
    if code == "rule_set_in_use" {
        ApiError::new(StatusCode::CONFLICT, code)
    } else {
        error(code)
    }
}

impl Engine {
    pub async fn update_added_rules(
        self: &Arc<Self>,
        req: SettingsRequest<AddedRulesUpdate>,
    ) -> Result<(), ApiError> {
        let base = self.view();
        if !current(
            &base,
            &req,
            &base.options.added_rules.revision,
            &req.settings.revision,
        ) {
            return Err(error(CONFLICT));
        }
        let options = base.options.clone();
        let (next, staged, reload) = blocking(move || prepare_rules(&options, req.settings))
            .await
            .map_err(error)?;
        let change = profile_change(&base, next, reload).await.map_err(error)?;
        self.commit_change(&base, change, move || staged.persist())
            .await
            .map_err(rules_commit_error)
    }

    pub async fn change_rule_set(self: &Arc<Self>, req: RuleSetRequest) -> Result<(), ApiError> {
        let _mutation = self.rule_set_lock.try_lock().map_err(|_| error(CONFLICT))?;
        let base = self.view();
        if !base.status.running {
            return Err(error(CONFLICT));
        }
        let cancel = base.cancel.clone();
        let transport = RuleTransport::new(&base.tunnel, &base.raw, move || !cancel.is_cancelled());
        let prepared = base
            .options
            .rule_sets
            .prepare(
                &base.options.home_dir,
                &base.status.boot_id,
                &req,
                &transport,
                &base.cancel,
            )
            .await
            .map_err(|code| {
                rule_set_error(if base.cancel.is_cancelled() {
                    CONFLICT
                } else {
                    code
                })
            })?;

        // 下载和编译都不占跨进程锁。此时目录可能已交换，附加规则引用也可能已变化。
        let storage = self
            .portable_lock(false)
            .await
            .map_err(|_| error(CONFLICT))?;
        let latest = self.view();
        if !latest.status.running
            || latest.status.boot_id != req.boot_id
            || latest.options.store_generation != base.options.store_generation
            || latest.options.rule_sets.revision != req.expected_revision
            || base.cancel.is_cancelled()
        {
            return Err(error(CONFLICT));
        }
        let options = latest.options.clone();
        let (next, prepared, staged, reload) = blocking(move || {
            if req.action == "delete" {
                check_delete(&options, &prepared)?;
            }
            let reload = prepared.content_changed()
                && !options.profile.is_empty()
                && !options.custom_rules
                && options
                    .added_rules
                    .effective(options.profile_rules.as_ref())
                    .iter()
                    .any(|r| r.kind == "RULE-SET" && r.payload == req.item.id);
            let path = RuleSetCatalog::path(&options.home_dir);
            let staged = Staged::new(path, prepared.catalog())?;
            let mut next = (*options).clone();
            next.rule_sets.clone_from(prepared.catalog());
            Ok((next, prepared, staged, reload))
        })
        .await
        .map_err(rule_set_error)?;
        let change = profile_change(&latest, next, reload)
            .await
            .map_err(rule_set_error)?;
        let home = latest.options.home_dir.clone();
        self.commit_change(&latest, change, move || {
            let _storage = storage;
            staged.persist()?;
            prepared.commit(&home);
            Ok(())
        })
        .await
        .map_err(rules_commit_error)
    }
}
