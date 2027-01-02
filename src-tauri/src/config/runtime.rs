use serde_yaml_ng::Mapping;
use std::collections::{HashMap, HashSet};
use tristr::alias::String;

#[derive(Default, Clone)]
pub struct IRuntime {
    pub config: Option<Mapping>,
    pub(crate) profile_inputs_loaded: bool,
    pub(crate) dns_override: Option<super::dns::DnsOverrideState>,
    // Keys seen in the profile pipeline, including merge and script output.
    pub exists_keys: HashSet<String>,
    // TODO 或许可以用 FixMap 来存储以提升效率
    pub chain_logs: HashMap<String, Vec<(String, String)>>,
}

impl IRuntime {
    pub(crate) fn complete_profile_config(&self) -> Option<&Mapping> {
        if !self.profile_inputs_loaded
            || self
                .chain_logs
                .values()
                .flatten()
                .any(|(level, _)| level == "exception")
        {
            return None;
        }
        self.config.as_ref()
    }
}

#[test]
fn incomplete_renders_cannot_authorize_selection_removal() {
    let mut runtime = IRuntime {
        config: Some(Mapping::new()),
        ..Default::default()
    };
    assert!(runtime.complete_profile_config().is_none());
    runtime.profile_inputs_loaded = true;
    assert!(runtime.complete_profile_config().is_some());
    runtime
        .chain_logs
        .insert("script".into(), vec![("exception".into(), "failed".into())]);
    assert!(runtime.complete_profile_config().is_none());
}
