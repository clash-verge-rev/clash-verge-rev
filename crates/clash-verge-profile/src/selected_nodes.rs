use super::PrfSelected;
use std::collections::HashSet;
use tristr::alias::String;

pub struct SelectedGroup<'a> {
    pub members: Option<&'a [std::string::String]>,
    pub current: Option<&'a str>,
    pub selectable: bool,
}

#[derive(Debug, PartialEq, Eq)]
pub struct SelectedNodesPlan {
    pub selected: Vec<PrfSelected>,
    pub activations: Vec<(String, String)>,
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
    previous: Option<&'a Snapshot>,
    current: &'a Snapshot,
    lookup: impl Fn(&'a Snapshot, &str) -> Option<SelectedGroup<'a>>,
) -> SelectedNodesPlan {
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
                plan.activations.push((group_name.clone(), node.clone()));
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
