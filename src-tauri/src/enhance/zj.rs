//! ZJ 定制：所有 ZJ 自己加的配置处理都放在这里，官方文件里只留调用。
//!
//! 1. 默认打开进程查找（`find-process-mode: always`），让连接页能显示进程。
//! 2. ZJ 规则：单独存在 `profiles/zj-rules.yaml`（随 profiles 一起备份），
//!    支持分组（groups，旧文件里叫 sections，照样能读）、注释，生成配置时翻译成 Mihomo 规则，插到规则列表最前面。
//!    - `PROCESS-NAME`（或不写 type）沿用 Surge 写法：名称 / 完整路径 / 以 `/` 结尾的 App 整包，可用 `*` `?` 通配；
//!    - `AND` / `OR` / `NOT` 逻辑组合规则：值写为 `((条件1),(条件2))`，支持嵌套及子条件里的 Surge 进程写法和 `no-resolve`；
//!    - 其它类型直接写成 `TYPE,value,policy[,no-resolve]`。

use std::collections::HashSet;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Deserializer, Serialize};
use serde_yaml_ng::{Mapping, Value};

use crate::cmd::{CmdResult, StringifyErr as _};
use crate::utils::dirs;

const RULES_FILE: &str = "zj-rules.yaml";
const LEGACY_PROCESS_RULES_FILE: &str = "zj-process-rules.yaml";
const BUILTIN_POLICIES: [&str; 5] = ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE"];
const PROCESS_NAME: &str = "PROCESS-NAME";

/// `TYPE,value,policy` 形式、Mihomo 能识别的基础规则类型。
/// SUB-RULE / MATCH 这些没有值或带子规则表引用的写法不支持。
const SIMPLE_TYPES: [&str; 29] = [
    "DOMAIN",
    "DOMAIN-SUFFIX",
    "DOMAIN-KEYWORD",
    "DOMAIN-WILDCARD",
    "DOMAIN-REGEX",
    "GEOSITE",
    "GEOIP",
    "SRC-GEOIP",
    "IP-ASN",
    "SRC-IP-ASN",
    "IP-CIDR",
    "IP-CIDR6",
    "SRC-IP-CIDR",
    "IP-SUFFIX",
    "SRC-IP-SUFFIX",
    "SRC-PORT",
    "DST-PORT",
    "IN-PORT",
    "DSCP",
    "PROCESS-NAME",
    "PROCESS-PATH",
    "PROCESS-NAME-REGEX",
    "PROCESS-PATH-REGEX",
    "NETWORK",
    "UID",
    "IN-TYPE",
    "IN-USER",
    "IN-NAME",
    "RULE-SET",
];

/// Mihomo 逻辑组合规则类型（`TYPE,((条件1),(条件2)),policy`）。
const LOGIC_TYPES: [&str; 3] = ["AND", "OR", "NOT"];

/// 可以带 `no-resolve` 的类型。
const NO_RESOLVE_TYPES: [&str; 6] = ["IP-CIDR", "IP-CIDR6", "IP-SUFFIX", "IP-ASN", "GEOIP", "RULE-SET"];

pub fn is_logic_type(rule_type: &str) -> bool {
    LOGIC_TYPES.contains(&rule_type)
}

/// YAML 里 `value: 443`、`name: 2024` 这类数字也当成字符串读。
fn scalar_string<'de, D: Deserializer<'de>>(deserializer: D) -> Result<String, D::Error> {
    let value = Value::deserialize(deserializer)?;
    match value {
        Value::String(s) => Ok(s),
        Value::Number(n) => Ok(n.to_string()),
        Value::Bool(b) => Ok(b.to_string()),
        Value::Null => Ok(String::new()),
        _ => Err(serde::de::Error::custom("需要一个文字值")),
    }
}

fn opt_scalar_string<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Option<String>, D::Error> {
    let text = scalar_string(deserializer)?;
    Ok(if text.trim().is_empty() { None } else { Some(text) })
}

/// 一条 ZJ 规则。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ZjRule {
    /// 规则类型；不写时当作 `PROCESS-NAME`（兼容旧的进程规则文件）。
    #[serde(rename = "type", default, deserialize_with = "opt_scalar_string")]
    pub rule_type: Option<String>,
    #[serde(deserialize_with = "scalar_string")]
    pub value: String,
    #[serde(deserialize_with = "scalar_string")]
    pub policy: String,
    #[serde(default, skip_serializing_if = "Option::is_none", deserialize_with = "opt_scalar_string")]
    pub comment: Option<String>,
    #[serde(default = "default_true")]
    pub enabled: bool,
    #[serde(rename = "no-resolve", default)]
    pub no_resolve: bool,
}

const fn default_true() -> bool {
    true
}

impl ZjRule {
    fn type_name(&self) -> String {
        self.rule_type
            .as_deref()
            .map(str::trim)
            .filter(|t| !t.is_empty())
            .map_or_else(|| PROCESS_NAME.to_owned(), str::to_uppercase)
    }

    /// 翻译成 Mihomo 规则字符串；写法不合法时返回 None。
    pub fn to_mihomo(&self) -> Option<String> {
        let rule_type = self.type_name();
        let policy = self.policy.trim();
        if policy.is_empty() || policy.contains(',') {
            return None;
        }
        if rule_type == PROCESS_NAME {
            return to_mihomo_rule(&self.value, policy);
        }
        if is_logic_type(&rule_type) {
            let payload = translate_logic_expr(&rule_type, &self.value).ok()?;
            return Some(format!("{rule_type},{payload},{policy}"));
        }
        let value = self.value.trim();
        if !SIMPLE_TYPES.contains(&rule_type.as_str()) || value.is_empty() || value.contains(',') {
            return None;
        }
        let suffix = if self.no_resolve && NO_RESOLVE_TYPES.contains(&rule_type.as_str()) {
            ",no-resolve"
        } else {
            ""
        };
        Some(format!("{rule_type},{value},{policy}{suffix}"))
    }
}

/// 规则分组（和策略组 proxy-groups 无关，只是把规则归类，比如 Apple、Google）。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ZjRuleGroup {
    #[serde(default, deserialize_with = "scalar_string")]
    pub name: String,
    /// 分组备注
    #[serde(default, skip_serializing_if = "Option::is_none", deserialize_with = "opt_scalar_string")]
    pub comment: Option<String>,
    #[serde(default)]
    pub rules: Vec<ZjRule>,
}

#[derive(Debug, Default, Clone, Serialize, Deserialize)]
pub struct ZjRulesFile {
    #[serde(default)]
    pub groups: Vec<ZjRuleGroup>,
    /// 旧版文件的分组键名，读取后并入 `groups`（排在前面）。
    #[serde(default, skip_serializing)]
    pub sections: Vec<ZjRuleGroup>,
    /// 未分组的规则（旧版进程规则文件也是这个字段）。
    #[serde(default)]
    pub rules: Vec<ZjRule>,
}

impl ZjRulesFile {
    /// 按文件顺序：先各分组从上到下，再未分组。
    pub fn all_rules(&self) -> impl Iterator<Item = &ZjRule> {
        self.groups.iter().flat_map(|g| g.rules.iter()).chain(self.rules.iter())
    }
}

/// 文件内容为空或只有注释时，当作空文件。
pub fn parse_rules_file(text: &str) -> anyhow::Result<ZjRulesFile> {
    let only_comments = text
        .lines()
        .all(|line| line.trim().is_empty() || line.trim_start().starts_with('#'));
    if only_comments {
        return Ok(ZjRulesFile::default());
    }
    let mut file = serde_yaml_ng::from_str::<Option<ZjRulesFile>>(text)?.unwrap_or_default();
    if !file.sections.is_empty() {
        let mut merged = std::mem::take(&mut file.sections);
        merged.append(&mut file.groups);
        file.groups = merged;
    }
    Ok(file)
}

/// 保存前的校验，返回第一处错误的说明。
pub fn validate_rules_file(file: &ZjRulesFile) -> Result<(), String> {
    let mut names = HashSet::new();
    for group in &file.groups {
        let name = group.name.trim();
        if name.is_empty() {
            return Err("分组名不能为空".into());
        }
        if !names.insert(name.to_owned()) {
            return Err(format!("分组名重复：{name}"));
        }
    }
    let located = file
        .groups
        .iter()
        .flat_map(|g| g.rules.iter().map(move |r| (g.name.as_str(), r)))
        .chain(file.rules.iter().map(|r| ("未分组", r)));
    for (group, rule) in located {
        let rule_type = rule.type_name();
        let what = format!("「{group}」里的规则 {rule_type},{}", rule.value.trim());
        if rule.value.trim().is_empty() {
            return Err(format!("{what}：值不能为空"));
        }
        if rule.policy.trim().is_empty() || rule.policy.contains(',') {
            return Err(format!("{what}：策略为空或含有英文逗号"));
        }
        if is_logic_type(&rule_type) {
            translate_logic_expr(&rule_type, &rule.value).map_err(|err| format!("{what}：{err}"))?;
        } else {
            if rule.value.contains(',') {
                return Err(format!("{what}：值里不能有英文逗号"));
            }
            if !SIMPLE_TYPES.contains(&rule_type.as_str()) {
                return Err(format!("{what}：不支持的规则类型"));
            }
        }
        if rule.to_mihomo().is_none() {
            return Err(format!("{what}：写法不正确"));
        }
    }
    Ok(())
}

fn rules_path() -> anyhow::Result<PathBuf> {
    Ok(dirs::app_profiles_dir()?.join(RULES_FILE))
}

/// 一次性迁移：新文件不存在、旧的 `zj-process-rules.yaml` 存在时，把旧文件搬过来。
/// 旧格式（顶层 `rules:`，没有 type）在新格式里就是“未分组”的进程规则，内容不用改。
fn migrate_legacy(new_path: &Path, legacy_path: &Path) {
    if new_path.exists() || !legacy_path.exists() {
        return;
    }
    if let Some(parent) = new_path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    if std::fs::rename(legacy_path, new_path).is_err()
        && let Ok(text) = std::fs::read_to_string(legacy_path)
        && std::fs::write(new_path, text).is_ok()
    {
        let _ = std::fs::remove_file(legacy_path);
    }
}

fn prepared_rules_path() -> anyhow::Result<PathBuf> {
    let path = rules_path()?;
    migrate_legacy(&path, &dirs::app_home_dir()?.join(LEGACY_PROCESS_RULES_FILE));
    Ok(path)
}

fn load_rules() -> ZjRulesFile {
    let Ok(path) = prepared_rules_path() else {
        return ZjRulesFile::default();
    };
    let Ok(text) = std::fs::read_to_string(path) else {
        return ZjRulesFile::default();
    };
    match parse_rules_file(&text) {
        Ok(file) => file,
        Err(err) => {
            log::warn!(target: "app", "ZJ 规则文件格式有误，已忽略：{err}");
            ZjRulesFile::default()
        }
    }
}

/// 生成最终配置时调用。
pub fn apply(config: Mapping) -> Mapping {
    let config = apply_find_process_mode(config);
    apply_zj_rules(config, &load_rules())
}

/// Mihomo 默认 `find-process-mode: strict`，只有存在进程规则时才查进程，
/// 导致连接页的“进程”列为空。这里默认补成 `always`，明确写了的值保持不动。
fn apply_find_process_mode(mut config: Mapping) -> Mapping {
    let key = Value::from("find-process-mode");
    let already_set = config
        .get(&key)
        .and_then(Value::as_str)
        .is_some_and(|s| !s.trim().is_empty());
    if !already_set {
        config.insert(key, Value::from("always"));
    }
    config
}

fn known_policies(config: &Mapping) -> HashSet<String> {
    let mut names: HashSet<String> = BUILTIN_POLICIES.iter().map(|s| (*s).to_owned()).collect();
    for key in ["proxies", "proxy-groups"] {
        if let Some(list) = config.get(key).and_then(Value::as_sequence) {
            for item in list {
                if let Some(name) = item.get("name").and_then(Value::as_str) {
                    names.insert(name.to_owned());
                }
            }
        }
    }
    names
}

fn apply_zj_rules(mut config: Mapping, file: &ZjRulesFile) -> Mapping {
    let policies = known_policies(&config);
    let translated: Vec<Value> = file
        .all_rules()
        .filter(|rule| rule.enabled && policies.contains(rule.policy.trim()))
        .filter_map(ZjRule::to_mihomo)
        .map(Value::from)
        .collect();
    if translated.is_empty() {
        return config;
    }
    let key = Value::from("rules");
    let mut merged = translated;
    if let Some(existing) = config.get(&key).and_then(Value::as_sequence) {
        merged.extend(existing.iter().cloned());
    }
    config.insert(key, Value::Sequence(merged));
    config
}

/// 把 Surge 的 PROCESS-NAME 写法翻译成不带策略的 `TYPE,value`；写法不合法时返回 None。
pub fn translate_process_matcher(value: &str) -> Option<String> {
    let value = value.trim();
    if value.is_empty() || value.contains(',') {
        return None;
    }
    let wildcard = value.contains('*') || value.contains('?');
    let rule = if !value.starts_with('/') {
        if wildcard {
            format!("PROCESS-NAME-REGEX,^{}$", glob_to_regex(value))
        } else {
            format!("PROCESS-NAME,{value}")
        }
    } else if value.len() > 1 && value.ends_with('/') {
        format!("PROCESS-PATH-REGEX,^{}", glob_to_regex(value))
    } else if wildcard {
        format!("PROCESS-PATH-REGEX,^{}$", glob_to_regex(value))
    } else {
        format!("PROCESS-PATH,{value}")
    };
    Some(rule)
}

/// 把 Surge 的 PROCESS-NAME 写法翻译成 Mihomo 规则字符串；写法不合法时返回 None。
pub fn to_mihomo_rule(value: &str, policy: &str) -> Option<String> {
    if policy.is_empty() || policy.contains(',') {
        return None;
    }
    let rule = translate_process_matcher(value)?;
    Some(format!("{rule},{policy}"))
}

const MAX_LOGIC_DEPTH: usize = 16;

fn unwrap_parens(input: &str) -> Result<&str, String> {
    let s = input.trim();
    if !s.starts_with('(') || !s.ends_with(')') {
        return Err("逻辑表达式必须用一对英文括号包裹，例如 ((NETWORK,UDP),(DST-PORT,3478))".into());
    }
    let mut depth: i32 = 0;
    for (idx, ch) in s.char_indices() {
        match ch {
            '(' => depth += 1,
            ')' => {
                depth -= 1;
                if depth < 0 {
                    return Err("括号不匹配".into());
                }
                if depth == 0 && idx + ch.len_utf8() < s.len() {
                    return Err("最外层必须由一对完整括号包裹".into());
                }
            }
            _ => {}
        }
    }
    if depth != 0 {
        return Err("括号不匹配".into());
    }
    Ok(&s[1..s.len() - 1])
}

fn split_top_level_commas(input: &str) -> Result<Vec<&str>, String> {
    let mut parts = Vec::new();
    let mut depth: i32 = 0;
    let mut start = 0;
    for (idx, ch) in input.char_indices() {
        match ch {
            '(' => depth += 1,
            ')' => {
                depth -= 1;
                if depth < 0 {
                    return Err("括号不匹配".into());
                }
            }
            ',' if depth == 0 => {
                parts.push(&input[start..idx]);
                start = idx + 1;
            }
            _ => {}
        }
    }
    if depth != 0 {
        return Err("括号不匹配".into());
    }
    parts.push(&input[start..]);
    Ok(parts)
}

/// 校验并翻译 AND / OR / NOT 逻辑规则值（如 `((PROCESS-NAME,/Applications/Google Chrome.app/),(NETWORK,UDP))`）。
/// 子条件支持递归嵌套、Surge 进程写法自动翻译及 IP 类子条件的 `no-resolve`。
pub fn translate_logic_expr(logic_type: &str, raw: &str) -> Result<String, String> {
    translate_logic_expr_depth(logic_type, raw, 0)
}

fn translate_logic_expr_depth(logic_type: &str, raw: &str, depth: usize) -> Result<String, String> {
    if depth > MAX_LOGIC_DEPTH {
        return Err("逻辑嵌套层级过深".into());
    }
    let op = logic_type.trim().to_uppercase();
    if !is_logic_type(&op) {
        return Err(format!("不支持的逻辑类型：{op}"));
    }
    let inner = unwrap_parens(raw)?.trim();
    if inner.is_empty() {
        return Err(format!("{op} 规则缺少子条件"));
    }
    let items = split_top_level_commas(inner)?;
    if op == "NOT" && items.len() != 1 {
        return Err("NOT 规则必须且只能包含 1 个子条件".into());
    }
    let mut out = Vec::with_capacity(items.len());
    for item in items {
        let item_inner = unwrap_parens(item)
            .map_err(|_| format!("每个子条件都必须用英文括号包裹：{item}"))?
            .trim();
        let Some(comma) = item_inner.find(',') else {
            return Err(format!("子条件缺少值：{item}"));
        };
        let sub_type = item_inner[..comma].trim().to_uppercase();
        let rest = item_inner[comma + 1..].trim();
        if sub_type.is_empty() || rest.is_empty() {
            return Err(format!("子条件类型或值不能为空：{item}"));
        }
        if is_logic_type(&sub_type) {
            let nested = translate_logic_expr_depth(&sub_type, rest, depth + 1)?;
            out.push(format!("({sub_type},{nested})"));
            continue;
        }
        if !SIMPLE_TYPES.contains(&sub_type.as_str()) {
            return Err(format!("子条件不支持规则类型：{sub_type}"));
        }
        let segs = split_top_level_commas(rest)?;
        let (sub_val, sub_no_resolve) = match segs.as_slice() {
            [v] => (v.trim(), false),
            [v, flag] if flag.trim().eq_ignore_ascii_case("no-resolve") => {
                if !NO_RESOLVE_TYPES.contains(&sub_type.as_str()) {
                    return Err(format!("子条件 {sub_type} 不支持 no-resolve"));
                }
                (v.trim(), true)
            }
            _ => return Err(format!("子条件格式有误或含有多余逗号：{item}")),
        };
        if sub_val.is_empty() {
            return Err(format!("子条件 {sub_type} 的值不能为空"));
        }
        if sub_type == PROCESS_NAME {
            let matcher = translate_process_matcher(sub_val)
                .ok_or_else(|| format!("子条件进程写法有误：{sub_val}"))?;
            out.push(format!("({matcher})"));
        } else {
            let suffix = if sub_no_resolve { ",no-resolve" } else { "" };
            out.push(format!("({sub_type},{sub_val}{suffix})"));
        }
    }
    Ok(format!("({})", out.join(",")))
}

fn glob_to_regex(glob: &str) -> String {
    let mut out = String::with_capacity(glob.len() * 2);
    for ch in glob.chars() {
        match ch {
            '*' => out.push_str(".*"),
            '?' => out.push('.'),
            '\\' | '.' | '+' | '(' | ')' | '|' | '[' | ']' | '{' | '}' | '^' | '$' => {
                out.push('\\');
                out.push(ch);
            }
            _ => out.push(ch),
        }
    }
    out
}

/// 读取 ZJ 规则文件（YAML 原文，含注释）。文件不存在时返回空字符串。
#[tauri::command]
#[specta::specta]
pub async fn zj_read_rules() -> CmdResult<String> {
    let path = prepared_rules_path().stringify_err()?;
    match tokio::fs::read_to_string(&path).await {
        Ok(text) => Ok(text),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(String::new()),
        Err(err) => Err(err).stringify_err(),
    }
}

/// 保存 ZJ 规则文件（原文照写，注释保留）。先校验，有问题直接报错不写入。
#[tauri::command]
#[specta::specta]
pub async fn zj_save_rules(content: String) -> CmdResult<()> {
    let parsed = parse_rules_file(&content).map_err(|err| anyhow::anyhow!("YAML 格式有误：{err}")).stringify_err()?;
    validate_rules_file(&parsed).map_err(anyhow::Error::msg).stringify_err()?;
    let path = prepared_rules_path().stringify_err()?;
    if let Some(parent) = path.parent() {
        tokio::fs::create_dir_all(parent).await.stringify_err()?;
    }
    tokio::fs::write(&path, content).await.stringify_err()
}

/// ZJ 规则文件的完整路径（界面底部显示用）。
#[tauri::command]
#[specta::specta]
pub async fn zj_rules_path() -> CmdResult<String> {
    rules_path().map(|p| p.to_string_lossy().into_owned()).stringify_err()
}

// ---------- ZJ 页面设置（profiles/zj-settings.json） ----------
// 所有 ZJ 页面的界面设置（列宽、列顺序、显示哪些列、布局、上次用的规则分组…）都存这里，
// 不用官方的 localStorage，和 zj-rules.yaml 一样放在 profiles 里，备份时一起带走。

const SETTINGS_FILE: &str = "zj-settings.json";

fn settings_path() -> anyhow::Result<PathBuf> {
    Ok(dirs::app_profiles_dir()?.join(SETTINGS_FILE))
}

/// 设置内容必须是一个 JSON 对象；返回格式化后的文本。
fn normalize_settings(content: &str) -> anyhow::Result<String> {
    let value: serde_json::Value = serde_json::from_str(content)?;
    if !value.is_object() {
        anyhow::bail!("ZJ 设置应该是一个 JSON 对象");
    }
    Ok(serde_json::to_string_pretty(&value)? + "\n")
}

fn read_settings_at(path: &Path) -> anyhow::Result<String> {
    match std::fs::read_to_string(path) {
        Ok(text) => Ok(text),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(String::new()),
        Err(err) => Err(err.into()),
    }
}

/// 先写临时文件再改名，写到一半退出也不会把原文件弄坏。
fn write_settings_at(path: &Path, content: &str) -> anyhow::Result<()> {
    let text = normalize_settings(content)?;
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let tmp = path.with_extension("json.tmp");
    std::fs::write(&tmp, text)?;
    std::fs::rename(&tmp, path)?;
    Ok(())
}

/// 读取 ZJ 页面设置（JSON 原文）；文件不存在时返回空字符串。
#[tauri::command]
#[specta::specta]
pub async fn zj_read_settings() -> CmdResult<String> {
    let path = settings_path().stringify_err()?;
    tokio::task::spawn_blocking(move || read_settings_at(&path))
        .await
        .stringify_err()?
        .stringify_err()
}

/// 保存 ZJ 页面设置（整份 JSON 对象）。
#[tauri::command]
#[specta::specta]
pub async fn zj_write_settings(content: String) -> CmdResult<()> {
    let path = settings_path().stringify_err()?;
    tokio::task::spawn_blocking(move || write_settings_at(&path, &content))
        .await
        .stringify_err()?
        .stringify_err()
}

#[cfg(test)]
#[allow(clippy::expect_used, clippy::panic, clippy::unwrap_used, reason = "tests assert by panicking")]
mod tests {
    use super::{
        Mapping, Value, ZjRulesFile, apply_find_process_mode, apply_zj_rules, migrate_legacy, parse_rules_file,
        read_settings_at, to_mihomo_rule, validate_rules_file, write_settings_at,
    };

    fn rules_of(config: &Mapping) -> Vec<String> {
        config
            .get("rules")
            .and_then(Value::as_sequence)
            .expect("rules")
            .iter()
            .filter_map(Value::as_str)
            .map(str::to_owned)
            .collect()
    }

    fn base_config() -> Mapping {
        let mut config = Mapping::new();
        config.insert("rules".into(), Value::Sequence(vec!["MATCH,DIRECT".into()]));
        let mut group = Mapping::new();
        group.insert("name".into(), "代理".into());
        config.insert("proxy-groups".into(), Value::Sequence(vec![Value::Mapping(group)]));
        config
    }

    #[test]
    fn defaults_find_process_mode_to_always() {
        let result = apply_find_process_mode(Mapping::new());
        assert_eq!(result.get("find-process-mode").and_then(Value::as_str), Some("always"));
    }

    #[test]
    fn keeps_explicit_find_process_mode() {
        let mut config = Mapping::new();
        config.insert("find-process-mode".into(), "off".into());
        let result = apply_find_process_mode(config);
        assert_eq!(result.get("find-process-mode").and_then(Value::as_str), Some("off"));
    }

    #[test]
    fn translates_surge_style_values() {
        assert_eq!(to_mihomo_rule("Telegram", "Proxy").as_deref(), Some("PROCESS-NAME,Telegram,Proxy"));
        assert_eq!(
            to_mihomo_rule("Google*", "Proxy").as_deref(),
            Some("PROCESS-NAME-REGEX,^Google.*$,Proxy")
        );
        assert_eq!(
            to_mihomo_rule("/usr/bin/ssh", "DIRECT").as_deref(),
            Some("PROCESS-PATH,/usr/bin/ssh,DIRECT")
        );
        assert_eq!(
            to_mihomo_rule("/Applications/*.app/Contents/MacOS/*", "DIRECT").as_deref(),
            Some("PROCESS-PATH-REGEX,^/Applications/.*\\.app/Contents/MacOS/.*$,DIRECT")
        );
        assert_eq!(
            to_mihomo_rule("/Applications/ChatGPT.app/", "Proxy").as_deref(),
            Some("PROCESS-PATH-REGEX,^/Applications/ChatGPT\\.app/,Proxy")
        );
        assert_eq!(to_mihomo_rule("a,b", "Proxy"), None);
        assert_eq!(to_mihomo_rule("  ", "Proxy"), None);
    }

    #[test]
    fn legacy_file_is_ungrouped_process_rules() {
        let file = parse_rules_file("# 旧文件\nrules:\n  - value: Telegram\n    policy: REJECT\n").expect("parse");
        assert!(file.groups.is_empty());
        assert_eq!(file.rules.len(), 1);
        assert_eq!(file.rules[0].to_mihomo().as_deref(), Some("PROCESS-NAME,Telegram,REJECT"));
        assert!(file.rules[0].enabled);
    }

    #[test]
    fn empty_or_comment_only_file_is_empty() {
        assert!(parse_rules_file("").expect("empty").all_rules().next().is_none());
        assert!(parse_rules_file("# 只有注释\n\n").expect("comments").all_rules().next().is_none());
    }

    #[test]
    fn groups_then_ungrouped_prepended_and_skips_disabled_unknown() {
        let text = r"
groups:
  - name: Apple
    comment: 苹果全家
    rules:
      - type: DOMAIN-SUFFIX
        value: apple.com
        policy: 代理
        comment: 苹果
      - type: domain
        value: off.apple.com
        policy: DIRECT
        enabled: false
      - value: /Applications/Safari.app/
        policy: DIRECT
  - name: Google
    rules:
      - type: DOMAIN-KEYWORD
        value: google
        policy: NoSuchGroup
      - type: IP-CIDR
        value: 8.8.8.8/32
        policy: 代理
        no-resolve: true
      - type: IP-CIDR6
        value: 2001:4860::/32
        policy: 代理
      - type: DST-PORT
        value: 443
        policy: REJECT
rules:
  - value: Telegram
    policy: REJECT
";
        let file = parse_rules_file(text).expect("parse");
        assert!(validate_rules_file(&file).is_ok());
        let result = apply_zj_rules(base_config(), &file);
        assert_eq!(
            rules_of(&result),
            vec![
                "DOMAIN-SUFFIX,apple.com,代理",
                "PROCESS-PATH-REGEX,^/Applications/Safari\\.app/,DIRECT",
                "IP-CIDR,8.8.8.8/32,代理,no-resolve",
                "IP-CIDR6,2001:4860::/32,代理",
                "DST-PORT,443,REJECT",
                "PROCESS-NAME,Telegram,REJECT",
                "MATCH,DIRECT",
            ]
        );
    }

    #[test]
    fn no_resolve_only_for_ip_like_types() {
        let file = parse_rules_file("rules:\n  - type: DOMAIN\n    value: a.com\n    policy: DIRECT\n    no-resolve: true\n")
            .expect("parse");
        assert_eq!(file.rules[0].to_mihomo().as_deref(), Some("DOMAIN,a.com,DIRECT"));
    }

    #[test]
    fn translates_logic_rules_with_nesting_and_surge_process() {
        let text = r"
rules:
  - type: AND
    value: '((PROCESS-NAME,/Applications/Google Chrome.app/),(NETWORK,UDP),(DST-PORT,3478))'
    policy: REJECT-DROP
    no-resolve: true
  - type: AND
    value: '((NOT,((PROCESS-NAME,easytier*))), (IP-CIDR6,::/0,no-resolve))'
    policy: REJECT
  - type: OR
    value: '((DST-PORT,3478),(DST-PORT,5349),(DST-PORT,19302))'
    policy: 代理
  - type: NOT
    value: '((DOMAIN-SUFFIX,apple.com))'
    policy: DIRECT
";
        let file = parse_rules_file(text).expect("parse");
        assert!(validate_rules_file(&file).is_ok());
        let result = apply_zj_rules(base_config(), &file);
        assert_eq!(
            rules_of(&result),
            vec![
                "AND,((PROCESS-PATH-REGEX,^/Applications/Google Chrome\\.app/),(NETWORK,UDP),(DST-PORT,3478)),REJECT-DROP",
                "AND,((NOT,((PROCESS-NAME-REGEX,^easytier.*$))),(IP-CIDR6,::/0,no-resolve)),REJECT",
                "OR,((DST-PORT,3478),(DST-PORT,5349),(DST-PORT,19302)),代理",
                "NOT,((DOMAIN-SUFFIX,apple.com)),DIRECT",
                "MATCH,DIRECT",
            ]
        );
    }

    #[test]
    fn validation_rejects_bad_entries() {
        let bad = [
            "rules:\n  - type: DOMAIN\n    value: ''\n    policy: DIRECT\n",
            "rules:\n  - type: DOMAIN\n    value: a,b\n    policy: DIRECT\n",
            "rules:\n  - type: DOMAIN\n    value: a.com\n    policy: 'A,B'\n",
            "rules:\n  - type: AND\n    value: ((DOMAIN a.com))\n    policy: DIRECT\n",
            "rules:\n  - type: AND\n    value: ()\n    policy: DIRECT\n",
            "rules:\n  - type: NOT\n    value: ((DOMAIN,a.com),(DOMAIN,b.com))\n    policy: DIRECT\n",
            "rules:\n  - type: AND\n    value: ((DOMAIN,a.com,no-resolve),(NETWORK,UDP))\n    policy: DIRECT\n",
            "rules:\n  - type: OR\n    value: (DOMAIN,a.com)\n    policy: DIRECT\n",
            "rules:\n  - type: AND\n    value: ((UNKNOWN,a.com),(NETWORK,UDP))\n    policy: DIRECT\n",
            "rules:\n  - type: WHATEVER\n    value: x\n    policy: DIRECT\n",
            "groups:\n  - name: ''\n    rules: []\n",
            "groups:\n  - name: A\n  - name: A\n",
            "sections:\n  - name: A\ngroups:\n  - name: A\n",
        ];
        for text in bad {
            let file = parse_rules_file(text).expect("parse");
            assert!(validate_rules_file(&file).is_err(), "should reject: {text}");
        }
        assert!(parse_rules_file("rules: [1, 2]").is_err());
        assert!(validate_rules_file(&ZjRulesFile::default()).is_ok());
    }

    #[test]
    fn reads_legacy_sections_key_before_groups() {
        let text = "sections:\n  - name: Old\n    rules:\n      - {type: DOMAIN, value: old.com, policy: DIRECT}\ngroups:\n  - name: New\n    comment: 新的\n    rules:\n      - {type: DOMAIN, value: new.com, policy: DIRECT}\n";
        let file = parse_rules_file(text).expect("parse");
        assert!(file.sections.is_empty());
        let names: Vec<_> = file.groups.iter().map(|g| g.name.as_str()).collect();
        assert_eq!(names, vec!["Old", "New"]);
        assert_eq!(file.groups[1].comment.as_deref(), Some("新的"));
        assert!(validate_rules_file(&file).is_ok());
        let result = apply_zj_rules(base_config(), &file);
        assert_eq!(rules_of(&result), vec!["DOMAIN,old.com,DIRECT", "DOMAIN,new.com,DIRECT", "MATCH,DIRECT"]);
    }

    #[test]
    fn migrates_legacy_file_once() {
        let dir = std::env::temp_dir().join(format!("zjrules-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let legacy = dir.join("zj-process-rules.yaml");
        let new_path = dir.join("profiles").join("zj-rules.yaml");
        std::fs::write(&legacy, "# 注释\nrules:\n  - value: Telegram\n    policy: DIRECT\n").unwrap();
        migrate_legacy(&new_path, &legacy);
        assert!(!legacy.exists());
        let text = std::fs::read_to_string(&new_path).unwrap();
        assert!(text.starts_with("# 注释"));
        // 新文件已存在时不再覆盖
        std::fs::write(&legacy, "rules: []\n").unwrap();
        migrate_legacy(&new_path, &legacy);
        assert!(std::fs::read_to_string(&new_path).unwrap().contains("Telegram"));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn settings_round_trip_and_reject_non_object() {
        let dir = std::env::temp_dir().join(format!("zjsettings-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let path = dir.join("profiles").join("zj-settings.json");
        assert_eq!(read_settings_at(&path).unwrap(), "");
        write_settings_at(&path, r#"{"zjconnection.table.widths":{"host":200},"zjrules.lastGroup":"Apple"}"#).unwrap();
        let text = read_settings_at(&path).unwrap();
        let value: serde_json::Value = serde_json::from_str(&text).unwrap();
        assert_eq!(value["zjconnection.table.widths"]["host"], 200);
        assert_eq!(value["zjrules.lastGroup"], "Apple");
        assert!(write_settings_at(&path, "[1,2]").is_err());
        assert!(write_settings_at(&path, "not json").is_err());
        // 写失败时原文件不变
        assert_eq!(read_settings_at(&path).unwrap(), text);
        assert!(!path.with_extension("json.tmp").exists());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
