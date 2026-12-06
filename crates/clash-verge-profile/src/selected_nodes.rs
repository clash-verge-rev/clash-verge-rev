use super::{PrfItem, PrfSelected};
use std::collections::{HashMap, HashSet};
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

pub fn remaining_activations(
    activations: &[(String, String)],
    completed: &HashMap<String, String>,
) -> Vec<(String, String)> {
    activations
        .iter()
        .filter(|(group_name, node)| completed.get(group_name) != Some(node))
        .cloned()
        .collect()
}

impl PrfItem {
    pub fn record_selection(&mut self, group_name: &str, node: &str) -> bool {
        let selected = self.selected.get_or_insert_with(Vec::new);
        match selected
            .iter_mut()
            .find(|entry| entry.name.as_deref() == Some(group_name))
        {
            Some(entry) => {
                if entry.now.as_deref() == Some(node) {
                    return false;
                }
                entry.now = Some(node.into());
            }
            None => selected.push(PrfSelected {
                name: Some(group_name.into()),
                now: Some(node.into()),
            }),
        }
        true
    }

    pub fn forget_selection(&mut self, group_name: &str) -> bool {
        let Some(mut selected) = self.selected.take() else {
            return false;
        };
        if !remove_selected_node(&mut selected, group_name) {
            self.selected = Some(selected);
            return false;
        }

        if !selected.is_empty() {
            self.selected = Some(selected);
        }
        true
    }
}

fn remove_selected_node(selected: &mut Vec<PrfSelected>, group_name: &str) -> bool {
    let original_len = selected.len();
    selected.retain(|entry| entry.name.as_deref() != Some(group_name));
    selected.len() != original_len
}

#[cfg(test)]
mod tests {
    use super::*;

    type Group = (
        &'static str,
        Option<Vec<std::string::String>>,
        Option<std::string::String>,
        bool,
    );

    struct Snapshot(Vec<Group>);

    fn snapshot(groups: Vec<(&'static str, &[&str], Option<&str>)>) -> Snapshot {
        Snapshot(
            groups
                .into_iter()
                .map(|(name, all, now)| {
                    (
                        name,
                        Some(all.iter().map(|node| (*node).to_owned()).collect()),
                        now.map(str::to_owned),
                        true,
                    )
                })
                .collect(),
        )
    }

    fn unselectable(mut snapshot: Snapshot) -> Snapshot {
        for group in &mut snapshot.0 {
            group.3 = false;
        }
        snapshot
    }

    fn lookup<'a>(snapshot: &'a Snapshot, name: &str) -> Option<SelectedGroup<'a>> {
        snapshot
            .0
            .iter()
            .find(|(group, ..)| *group == name)
            .map(|(_, members, current, selectable)| SelectedGroup {
                members: members.as_deref(),
                current: current.as_deref(),
                selectable: *selectable,
            })
    }

    fn selected(group: &str, node: &str) -> PrfSelected {
        PrfSelected {
            name: Some(group.into()),
            now: Some(node.into()),
        }
    }

    #[test]
    fn recording_a_selection_updates_or_adds_only_that_group() {
        let mut item = PrfItem::default();
        assert!(item.record_selection("Proxy", "Node A"));
        assert_eq!(item.selected, Some(vec![selected("Proxy", "Node A")]));
        assert!(
            !item.record_selection("Proxy", "Node A"),
            "the same node leaves the profile untouched"
        );
        assert!(item.record_selection("Proxy", "Node B"));
        assert!(item.record_selection("Fallback", "Node B"));
        assert_eq!(
            item.selected,
            Some(vec![selected("Proxy", "Node B"), selected("Fallback", "Node B")])
        );
    }

    #[test]
    fn forgetting_a_selection_removes_the_group_and_reports_whether_anything_changed() {
        let mut item = PrfItem::default();
        assert!(!item.forget_selection("Proxy"), "nothing recorded yet");
        assert_eq!(item.selected, None, "an absent list stays absent");
        item.selected = Some(vec![]);
        assert!(!item.forget_selection("Proxy"));
        assert_eq!(item.selected, Some(vec![]), "an empty list stays an empty list");
        item.record_selection("Proxy", "Node A");
        item.record_selection("Fallback", "Node B");
        assert!(item.forget_selection("Proxy"));
        assert_eq!(item.selected, Some(vec![selected("Fallback", "Node B")]));
        assert!(!item.forget_selection("Proxy"));
        assert!(item.forget_selection("Fallback"));
        assert_eq!(item.selected, None, "removing the last selection clears the list");
    }

    #[test]
    fn removes_only_the_requested_group_selection() {
        let mut selections = vec![selected("Proxy", "Node A"), selected("Fallback", "Node B")];

        assert!(remove_selected_node(&mut selections, "Proxy"));
        assert_eq!(selections, vec![selected("Fallback", "Node B")]);
    }

    #[test]
    fn removing_a_missing_group_is_idempotent() {
        let mut selections = vec![selected("Proxy", "Node A")];

        assert!(!remove_selected_node(&mut selections, "Missing"));
        assert_eq!(selections, vec![selected("Proxy", "Node A")]);
    }

    #[test]
    fn a_group_the_core_has_not_loaded_is_still_unsettled() {
        // The regression this pins. A provider-backed group is present but empty until its
        // provider loads, which on a cold start is exactly when restoring runs. Reconciling
        // produces no activation for it, so a restore that stopped after one re-check reported
        // success having left the group on the first entry of its `proxies:` list.
        let saved = vec![selected("provider-group", "saved")];
        let unloaded = snapshot(vec![("provider-group", &[], None)]);

        assert!(
            reconcile_selected_nodes(&saved, Some(&unloaded), &unloaded, lookup)
                .activations
                .is_empty(),
            "nothing can be activated while the group is empty"
        );
        assert_eq!(
            unsettled_selections(&saved, &unloaded, lookup),
            vec![String::from("provider-group")],
            "so the restore must keep looking rather than call it done"
        );
    }

    #[test]
    fn a_group_the_core_is_already_on_is_settled() {
        let saved = vec![selected("Proxy", "Node A")];
        let loaded = snapshot(vec![("Proxy", &["Node A", "Node B"], Some("Node A"))]);

        assert!(
            unsettled_selections(&saved, &loaded, lookup).is_empty(),
            "a group already on its node needs nothing, even though it produces no activation"
        );
    }

    #[test]
    fn a_group_on_the_wrong_node_is_unsettled() {
        // Covers a `select` that failed transiently: the group is loaded, the node exists, and
        // the core is simply not on it. Retrying is the only thing that fixes that.
        let saved = vec![selected("Proxy", "Node A")];
        let wrong = snapshot(vec![("Proxy", &["Node A", "Node B"], Some("Node B"))]);

        assert_eq!(
            unsettled_selections(&saved, &wrong, lookup),
            vec![String::from("Proxy")]
        );
    }

    #[test]
    fn a_record_without_a_group_or_node_is_not_waited_on() {
        // A malformed record cannot be satisfied by waiting, and holding the settle loop open
        // for it would delay giving up on everything else.
        let malformed = vec![
            PrfSelected {
                name: Some("Proxy".into()),
                now: None,
            },
            PrfSelected {
                name: None,
                now: Some("Node A".into()),
            },
        ];

        assert!(unsettled_selections(&malformed, &snapshot(vec![]), lookup).is_empty());
    }

    #[test]
    fn a_group_missing_from_both_snapshots_is_dropped_from_the_records() {
        // This is the pruning a profile switch wants and a core start must not do: the record is
        // gone from the plan, and `persist_reconciled_selected` writes the plan back. Pinned here
        // because it is why `ActivationRequest` distinguishes these cases — the predicate is right, the question is
        // only who is entitled to act on it.
        let saved = vec![selected("provider-group", "saved")];
        let empty = snapshot(vec![]);

        let plan = reconcile_selected_nodes(&saved, Some(&empty), &empty, lookup);

        assert!(
            plan.selected.is_empty(),
            "a group absent from both looks invalid, so the record is dropped"
        );
        assert_eq!(plan.repaired_count, 1, "and dropping it counts as a repair");
    }

    #[test]
    fn a_group_missing_from_only_the_second_snapshot_is_kept() {
        // Absent once is not evidence: only a group that was already absent when the first
        // snapshot was taken is treated as gone.
        let saved = vec![selected("provider-group", "saved")];
        let had_it = snapshot(vec![("provider-group", &["saved"], Some("saved"))]);
        let lost_it = snapshot(vec![]);

        let plan = reconcile_selected_nodes(&saved, Some(&had_it), &lost_it, lookup);

        assert_eq!(plan.selected, saved);
        assert_eq!(plan.repaired_count, 0);
    }

    #[test]
    fn keeps_valid_selection_and_activates_when_needed() {
        let saved = vec![selected("group", "saved")];
        let plan = reconcile_selected_nodes(
            &saved,
            None,
            &snapshot(vec![("group", &["current", "saved"], Some("current"))]),
            lookup,
        );

        assert_eq!(plan.selected, saved);
        assert_eq!(plan.activations, vec![("group".into(), "saved".into())]);
        assert_eq!(plan.repaired_count, 0);
    }

    #[test]
    fn replaces_missing_node_with_valid_current_node() {
        let snapshot = snapshot(vec![("group", &["current"], Some("current"))]);
        let plan = reconcile_selected_nodes(&[selected("group", "renamed-node")], Some(&snapshot), &snapshot, lookup);

        assert_eq!(plan.selected, vec![selected("group", "current")]);
        assert!(plan.activations.is_empty());
        assert_eq!(plan.repaired_count, 1);
    }

    #[test]
    fn validates_membership_in_group_not_global_existence() {
        let snapshot = snapshot(vec![
            ("group", &["current"], Some("current")),
            ("other-node", &[], None),
        ]);
        let plan = reconcile_selected_nodes(&[selected("group", "other-node")], Some(&snapshot), &snapshot, lookup);

        assert_eq!(plan.selected, vec![selected("group", "current")]);
        assert!(plan.activations.is_empty());
        assert_eq!(plan.repaired_count, 1);
    }

    #[test]
    fn does_not_activate_non_selectable_groups() {
        let snapshot = unselectable(snapshot(vec![("group", &["current", "saved"], Some("current"))]));

        let plan = reconcile_selected_nodes(&[selected("group", "saved")], None, &snapshot, lookup);

        assert_eq!(plan.selected, vec![selected("group", "current")]);
        assert!(plan.activations.is_empty());
        assert_eq!(plan.repaired_count, 1);
    }

    #[test]
    fn removes_selection_when_group_or_fallback_is_invalid() {
        let snapshot = snapshot(vec![("group", &["valid"], Some("invalid-current"))]);
        let plan = reconcile_selected_nodes(
            &[
                selected("missing-group", "node"),
                selected("group", "missing-node"),
                PrfSelected::default(),
            ],
            Some(&snapshot),
            &snapshot,
            lookup,
        );

        assert!(plan.selected.is_empty());
        assert!(plan.activations.is_empty());
        assert_eq!(plan.repaired_count, 3);
    }

    #[test]
    fn preserves_selection_until_missing_node_is_confirmed() {
        let saved = vec![selected("group", "saved")];
        let incomplete = snapshot(vec![("group", &[], None)]);
        let complete = snapshot(vec![("group", &["current"], Some("current"))]);

        let incomplete_plan = reconcile_selected_nodes(&saved, None, &incomplete, lookup);
        let one_snapshot_plan = reconcile_selected_nodes(&saved, None, &complete, lookup);

        assert_eq!(incomplete_plan.selected, saved);
        assert_eq!(incomplete_plan.repaired_count, 0);
        assert_eq!(one_snapshot_plan.selected, saved);
        assert_eq!(one_snapshot_plan.repaired_count, 0);
    }

    #[test]
    fn recovers_when_group_appears_in_second_snapshot() {
        let saved = vec![selected("group", "saved")];
        let incomplete = snapshot(vec![]);
        let complete = snapshot(vec![("group", &["current", "saved"], Some("current"))]);

        let plan = reconcile_selected_nodes(&saved, Some(&incomplete), &complete, lookup);

        assert_eq!(plan.selected, saved);
        assert_eq!(plan.activations, vec![("group".into(), "saved".into())]);
        assert_eq!(plan.repaired_count, 0);
    }

    #[test]
    fn keeps_last_selection_for_duplicate_group_entries() {
        let saved = vec![selected("group", "old"), selected("group", "new")];
        let snapshot = snapshot(vec![("group", &["old", "new"], Some("old"))]);

        let plan = reconcile_selected_nodes(&saved, None, &snapshot, lookup);

        assert_eq!(plan.selected, vec![selected("group", "new")]);
        assert_eq!(plan.activations, vec![("group".into(), "new".into())]);
        assert_eq!(plan.repaired_count, 1);
    }

    #[test]
    fn activates_valid_nodes_before_confirming_invalid_records() {
        let saved = vec![selected("valid-group", "saved"), selected("stale-group", "missing")];
        let first_snapshot = snapshot(vec![
            ("valid-group", &["current", "saved"], Some("current")),
            ("stale-group", &["fallback"], Some("fallback")),
        ]);

        assert!(selected_nodes_need_confirmation(&saved, &first_snapshot, lookup));
        let immediate_plan = reconcile_selected_nodes(&saved, None, &first_snapshot, lookup);

        assert_eq!(immediate_plan.selected, saved);
        assert_eq!(immediate_plan.activations, vec![("valid-group".into(), "saved".into())]);
        assert_eq!(immediate_plan.repaired_count, 0);
    }

    #[test]
    fn skips_only_activations_that_already_succeeded() {
        let activations = vec![
            ("first-group".into(), "saved".into()),
            ("second-group".into(), "new".into()),
            ("first-group".into(), "replacement".into()),
        ];
        let completed = HashMap::from([("first-group".into(), "saved".into())]);

        assert_eq!(
            remaining_activations(&activations, &completed),
            vec![
                ("second-group".into(), "new".into()),
                ("first-group".into(), "replacement".into()),
            ]
        );
    }

    #[test]
    fn confirmation_is_needed_only_for_a_node_its_group_no_longer_offers() {
        let loaded = snapshot(vec![("Proxy", &["Node A", "Node B"], Some("Node A"))]);

        assert!(
            !selected_nodes_need_confirmation(&[selected("Proxy", "Node A")], &loaded, lookup),
            "a saved node the group still offers needs no confirmation"
        );
        assert!(
            selected_nodes_need_confirmation(&[selected("Proxy", "Gone")], &loaded, lookup),
            "a saved node the group no longer offers needs confirmation"
        );
    }

    #[test]
    fn a_record_without_a_node_and_an_unrepairable_selection_count_as_repaired() {
        let no_node = vec![PrfSelected {
            name: Some("Proxy".into()),
            now: None,
        }];
        let empty = snapshot(vec![]);

        let plan = reconcile_selected_nodes(&no_node, None, &empty, lookup);
        assert_eq!(plan.repaired_count, 1, "a record without a node is dropped and counted");
        assert!(plan.selected.is_empty());

        let auto = unselectable(snapshot(vec![("Auto", &["Node A"], None)]));
        let plan = reconcile_selected_nodes(&[selected("Auto", "Gone")], Some(&auto), &auto, lookup);
        assert_eq!(
            plan.repaired_count, 1,
            "a non-selectable group offers no fallback, so the stale selection is dropped and counted"
        );
        assert!(plan.selected.is_empty());
    }
}
