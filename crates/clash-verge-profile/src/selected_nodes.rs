use super::{PrfItem, PrfSelected};
use std::collections::HashSet;
use tristr::alias::String;

#[derive(Debug, PartialEq, Eq)]
pub enum SelectionEdit {
    Unchanged,
    Repaired,
    Changed,
}

impl PrfItem {
    pub fn record_selected_node(&mut self, group: &str, node: &str) -> SelectionEdit {
        let selected = self.selected.get_or_insert_with(Vec::new);
        let Some(index) = selected.iter().rposition(|s| s.name.as_deref() == Some(group)) else {
            selected.push(PrfSelected {
                name: Some(group.into()),
                now: Some(node.into()),
            });
            return SelectionEdit::Changed;
        };
        let changed = selected[index].now.as_deref() != Some(node);
        if changed {
            selected[index].now = Some(node.into());
        }
        // Restoration uses the last occurrence. Earlier copies can keep retries pending.
        let removed = selected
            .extract_if(..index, |s| s.name.as_deref() == Some(group))
            .count();
        if changed {
            SelectionEdit::Changed
        } else if removed != 0 {
            SelectionEdit::Repaired
        } else {
            SelectionEdit::Unchanged
        }
    }

    pub fn forget_selected_node(&mut self, group: &str) -> SelectionEdit {
        if self.retain_selections(|name| name != group) {
            SelectionEdit::Changed
        } else {
            SelectionEdit::Unchanged
        }
    }

    pub fn retain_selected_groups(&mut self, configured: impl Fn(&str) -> bool) -> bool {
        self.retain_selections(|name| name == "GLOBAL" || configured(name))
    }

    fn retain_selections(&mut self, keep: impl Fn(&str) -> bool) -> bool {
        let Some(selected) = &mut self.selected else {
            return false;
        };
        let before = selected.len();
        selected.retain(|s| s.name.as_deref().is_none_or(&keep));
        if before == selected.len() {
            return false;
        }
        if selected.is_empty() {
            self.selected = None;
        }
        true
    }
}

pub struct SelectedGroup<'a> {
    pub members: Option<&'a [std::string::String]>,
    pub current: Option<&'a str>,
    pub selectable: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NodeActivation {
    pub group: String,
    pub node: String,
}

pub enum SelectionEvidence<'a, Snapshot> {
    Single(&'a Snapshot),
    Recheck {
        previous: &'a Snapshot,
        current: &'a Snapshot,
    },
}

#[derive(Debug, PartialEq, Eq)]
pub struct SelectedNodesPlan {
    pub selected: Vec<PrfSelected>,
    pub activations: Vec<NodeActivation>,
    pub repaired_count: usize,
}

fn node_is_available(available_nodes: &[std::string::String], node: &str) -> bool {
    available_nodes.iter().any(|available| available == node)
}

pub fn selected_nodes_need_confirmation<'a, Snapshot>(
    selected: &[PrfSelected],
    snapshot: &'a Snapshot,
    lookup: impl Fn(&'a Snapshot, &str) -> Option<SelectedGroup<'a>>,
) -> bool {
    selected.iter().any(|selected_item| {
        let (Some(group_name), Some(node)) = (&selected_item.name, &selected_item.now) else {
            return false;
        };
        let Some(group) = lookup(snapshot, group_name) else {
            return true;
        };
        let Some(available_nodes) = group.members.filter(|nodes| !nodes.is_empty()) else {
            return true;
        };
        !node_is_available(available_nodes, node)
    })
}

pub fn reconcile_selected_nodes<'a, Snapshot>(
    selected: &[PrfSelected],
    evidence: SelectionEvidence<'a, Snapshot>,
    lookup: impl Fn(&'a Snapshot, &str) -> Option<SelectedGroup<'a>>,
) -> SelectedNodesPlan {
    let (previous, current) = match evidence {
        SelectionEvidence::Single(snapshot) => (None, snapshot),
        SelectionEvidence::Recheck { previous, current } => (Some(previous), current),
    };
    let mut plan = SelectedNodesPlan {
        selected: Vec::with_capacity(selected.len()),
        activations: Vec::new(),
        repaired_count: 0,
    };
    let mut seen_groups = HashSet::new();
    let mut unique_selected = selected
        .iter()
        .rev()
        .filter(|item| item.name.as_deref().is_some_and(|name| seen_groups.insert(name)))
        .collect::<Vec<_>>();
    unique_selected.reverse();
    plan.repaired_count += selected.len() - unique_selected.len();

    for selected_item in unique_selected {
        let (Some(group_name), Some(node)) = (&selected_item.name, &selected_item.now) else {
            plan.repaired_count += 1;
            continue;
        };
        let Some(group) = lookup(current, group_name) else {
            if previous.is_some_and(|snapshot| lookup(snapshot, group_name).is_none()) {
                plan.repaired_count += 1;
            } else {
                plan.selected.push(selected_item.clone());
            }
            continue;
        };
        let Some(available_nodes) = group.members.filter(|nodes| !nodes.is_empty()) else {
            // Provider-backed groups can be temporarily incomplete immediately after a reload.
            plan.selected.push(selected_item.clone());
            continue;
        };
        if !group.selectable {
            let preferred_node = group
                .current
                .filter(|current| node_is_available(available_nodes, current))
                .or_else(|| node_is_available(available_nodes, node).then_some(node.as_str()));
            let Some(preferred_node) = preferred_node else {
                plan.repaired_count += 1;
                continue;
            };
            plan.repaired_count += usize::from(preferred_node != node.as_str());
            plan.selected.push(PrfSelected {
                name: Some(group_name.clone()),
                now: Some(preferred_node.into()),
            });
            continue;
        }

        if node_is_available(available_nodes, node) {
            plan.selected.push(selected_item.clone());
            if group.current != Some(node.as_str()) {
                plan.activations.push(NodeActivation {
                    group: group_name.clone(),
                    node: node.clone(),
                });
            }
            continue;
        }

        let missing_was_confirmed = previous
            .and_then(|snapshot| lookup(snapshot, group_name))
            .and_then(|group| group.members)
            .filter(|nodes| !nodes.is_empty())
            .is_some_and(|nodes| !node_is_available(nodes, node));
        if !missing_was_confirmed {
            plan.selected.push(selected_item.clone());
            continue;
        }

        plan.repaired_count += 1;
        if let Some(current_node) = group
            .current
            .filter(|current| node_is_available(available_nodes, current))
        {
            plan.selected.push(PrfSelected {
                name: Some(group_name.clone()),
                now: Some(current_node.into()),
            });
        }
    }

    plan
}

/// Returns recorded selections whose groups have not reached the requested node.
pub fn unsettled_selections<'a, Snapshot>(
    selected: &[PrfSelected],
    snapshot: &'a Snapshot,
    lookup: impl Fn(&'a Snapshot, &str) -> Option<SelectedGroup<'a>>,
) -> Vec<String> {
    selected
        .iter()
        .filter_map(|item| {
            let (Some(group_name), Some(node)) = (&item.name, &item.now) else {
                return None;
            };
            match lookup(snapshot, group_name) {
                Some(group) if group.current == Some(node.as_str()) => None,
                _ => Some(group_name.clone()),
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recording_over_duplicates_survives_restore_and_forget() -> Result<(), serde_yaml_ng::Error> {
        let mut item: PrfItem =
            serde_yaml_ng::from_str("selected: [{name: G, now: A}, {name: Other, now: X}, {name: G, now: B}]")?;
        let members = vec!["A".to_owned(), "B".to_owned()];
        for (node, expected) in [("B", SelectionEdit::Repaired), ("A", SelectionEdit::Changed)] {
            assert_eq!(item.record_selected_node("G", node), expected);
            assert_eq!(item.record_selected_node("G", node), SelectionEdit::Unchanged);
            let saved = item.selected.as_deref().unwrap_or_default();
            assert_eq!(saved.len(), 2);
            let plan = reconcile_selected_nodes(saved, SelectionEvidence::Single(&members), |nodes, group| {
                (group == "G").then_some(SelectedGroup {
                    members: Some(nodes),
                    current: None,
                    selectable: true,
                })
            });
            assert_eq!(
                plan.activations,
                vec![NodeActivation {
                    group: "G".into(),
                    node: node.into()
                }]
            );
        }
        assert_eq!(item.forget_selected_node("G"), SelectionEdit::Changed);
        assert_eq!(item.forget_selected_node("G"), SelectionEdit::Unchanged);
        assert_eq!(
            item.selected,
            Some(vec![PrfSelected {
                name: Some("Other".into()),
                now: Some("X".into())
            }])
        );
        assert_eq!(item.forget_selected_node("Other"), SelectionEdit::Changed);
        assert!(item.selected.is_none());
        Ok(())
    }

    #[test]
    fn refresh_keeps_global_and_groups_with_unloaded_members() -> Result<(), serde_yaml_ng::Error> {
        let mut item: PrfItem =
            serde_yaml_ng::from_str("selected: [{name: GLOBAL, now: G}, {name: HK, now: A}, {name: G, now: B}]")?;
        assert!(item.retain_selected_groups(|name| name == "G"));
        assert!(!item.retain_selected_groups(|name| name == "G"));
        let saved = item.selected.as_deref().unwrap_or_default();
        assert_eq!(
            saved.iter().filter_map(|s| s.name.as_deref()).collect::<Vec<_>>(),
            ["GLOBAL", "G"]
        );
        Ok(())
    }
}
