use crate::core::notify::NoticeStatus;
use anyhow::Result;
use clash_verge_dns_policy::SettingsOrigin;
pub(crate) use clash_verge_dns_policy::{DnsOverrideState, ProfileDnsSettings};
use clash_verge_draft::DraftTransaction;
use clash_verge_logging::{Type, logging, logging_error};
use clash_verge_task::scheduled_task::{self, CoalescingJob};
use std::sync::{
    LazyLock,
    atomic::{AtomicBool, Ordering},
};

use super::{Config, IVerge};
use crate::{core::handle::Handle, process::AsyncHandler};

static PENDING_DNS_OVERRIDE_NOTICE: AtomicBool = AtomicBool::new(false);

pub(crate) fn take_dns_override_notice() -> bool {
    PENDING_DNS_OVERRIDE_NOTICE.swap(false, Ordering::Relaxed)
}

impl IVerge {
    fn apply_dns_override(&mut self, state: &DnsOverrideState) -> bool {
        let uid = state.profile_uid();
        let update = match self.profile_dns_settings.get(uid) {
            Some(current) => state.reconcile(current, SettingsOrigin::Explicit),
            None => state.reconcile(&self.inherited_dns_settings(), SettingsOrigin::Inherited),
        };
        let Some(settings) = update else {
            return false;
        };
        self.profile_dns_settings.insert(uid.into(), settings);
        true
    }

    pub(crate) fn dns_settings_for(&self, profile_uid: &str) -> ProfileDnsSettings {
        self.profile_dns_settings
            .get(profile_uid)
            .cloned()
            .unwrap_or_else(|| self.inherited_dns_settings())
    }

    fn inherited_dns_settings(&self) -> ProfileDnsSettings {
        ProfileDnsSettings {
            enabled: self.enable_dns_settings.unwrap_or(false),
            confirmation: None,
        }
    }
}

static DNS_OVERRIDE_SYNC: LazyLock<CoalescingJob> = LazyLock::new(|| {
    AsyncHandler::start_driver(scheduled_task::coalescing(
        || async { logging_error!(Type::Config, Config::sync_dns_override().await) },
        || logging!(error, Type::Config, "DNS override synchronization panicked"),
    ))
});

impl Config {
    pub(crate) fn request_dns_override_sync() {
        DNS_OVERRIDE_SYNC.request();
    }

    pub(crate) async fn sync_dns_override() -> Result<()> {
        let _config_write = Self::lock_config_write().await;
        let state = Self::runtime().await.committed_snapshot().dns_override.clone();
        let Some(state) = state else {
            return Ok(());
        };
        let verge = Self::verge().await;
        let transaction = DraftTransaction::begin(vec![&verge])?;
        if !verge.edit_draft(|draft| draft.apply_dns_override(&state)) {
            return Ok(());
        }
        // The runtime is already committed; a disk failure cannot undo its effective settings.
        transaction.commit();
        if state.auto_disabled() {
            PENDING_DNS_OVERRIDE_NOTICE.store(true, Ordering::Relaxed);
            Handle::notice(NoticeStatus::DnsOverrideAutoDisabled, "");
        }
        let result = verge.committed_snapshot().save_file().await;
        Handle::refresh_verge();
        result
    }
}

#[cfg(test)]
mod tests {
    use super::{DnsOverrideState, ProfileDnsSettings};
    use crate::config::IVerge;
    use anyhow::Result;

    #[test]
    fn dns_override_confirmation_survives_restart_only_for_the_same_source() -> Result<()> {
        let source = Some("provider-dns".into());
        let confirmed = IVerge {
            profile_dns_settings: [(
                "one".into(),
                ProfileDnsSettings {
                    enabled: true,
                    confirmation: source.clone(),
                },
            )]
            .into(),
            ..IVerge::default()
        };
        let saved = serde_yaml_ng::to_string(&confirmed)?;
        let mut restarted: IVerge = serde_yaml_ng::from_str(&saved)?;
        let state = DnsOverrideState::new("one", source.clone(), restarted.dns_settings_for("one"));
        assert!(state.enabled());
        assert!(!restarted.apply_dns_override(&state));
        for (saved, source) in [
            (saved, Some("updated".into())),
            (
                "enable_dns_settings: true\ndns_override_confirmation: provider-dns".to_owned(),
                source,
            ),
        ] {
            let mut restarted: IVerge = serde_yaml_ng::from_str(&saved)?;
            let state = DnsOverrideState::new("one", source, restarted.dns_settings_for("one"));
            assert!(
                !state.enabled(),
                "a previous session must not bypass startup protection"
            );
            assert!(restarted.apply_dns_override(&state));
            assert!(!restarted.dns_settings_for("one").enabled);
        }
        Ok(())
    }

    #[test]
    fn dns_override_applies_only_to_current_preferences() {
        let mut verge = IVerge {
            enable_dns_settings: Some(true),
            ..IVerge::default()
        };
        let state = DnsOverrideState::new("one", Some("provider-dns".into()), verge.dns_settings_for("one"));
        assert!(verge.apply_dns_override(&state));
        assert!(!verge.dns_settings_for("one").enabled);
        assert!(!verge.apply_dns_override(&state));
        let disabled = DnsOverrideState::new("one", None, verge.dns_settings_for("one"));
        assert!(!verge.apply_dns_override(&disabled));
        assert!(!disabled.enabled());

        verge.profile_dns_settings.insert(
            "one".into(),
            ProfileDnsSettings {
                enabled: true,
                confirmation: Some("provider-dns".into()),
            },
        );
        assert!(!verge.apply_dns_override(&state));
        let settings = verge.dns_settings_for("one");
        assert!(settings.enabled);
        assert_eq!(settings.confirmation.as_deref(), Some("provider-dns"));
        let leaving = DnsOverrideState::new("one", None, settings);
        assert!(verge.apply_dns_override(&leaving));
        assert!(verge.dns_settings_for("one").confirmation.is_none());
    }

    #[test]
    fn automatic_disable_is_saved_only_for_the_affected_profile() -> Result<()> {
        let mut verge = IVerge {
            enable_dns_settings: Some(true),
            ..IVerge::default()
        };
        let first = DnsOverrideState::new("one", None, verge.dns_settings_for("one"));
        assert!(verge.apply_dns_override(&first));
        let protected = DnsOverrideState::new("two", Some("provider-dns".into()), verge.dns_settings_for("two"));
        assert!(verge.apply_dns_override(&protected));
        assert!(verge.dns_settings_for("one").enabled);
        assert!(!verge.dns_settings_for("two").enabled);
        assert!(verge.dns_settings_for("unvisited").enabled);
        assert_eq!(verge.enable_dns_settings, Some(true));
        let restarted: IVerge = serde_yaml_ng::from_str(&serde_yaml_ng::to_string(&verge)?)?;
        assert!(restarted.dns_settings_for("one").enabled);
        assert!(!restarted.dns_settings_for("two").enabled);
        Ok(())
    }

    #[test]
    fn switching_profiles_preserves_each_confirmation_until_its_source_changes() {
        let mut verge = IVerge::default();
        for uid in ["one", "two"] {
            verge.profile_dns_settings.insert(
                uid.into(),
                ProfileDnsSettings {
                    enabled: true,
                    confirmation: Some(uid.into()),
                },
            );
        }
        for uid in ["one", "two", "one"] {
            let state = DnsOverrideState::new(uid, Some(uid.into()), verge.dns_settings_for(uid));
            assert!(state.enabled());
            assert!(!verge.apply_dns_override(&state));
        }
        let updated = DnsOverrideState::new("two", Some("updated".into()), verge.dns_settings_for("two"));
        assert!(verge.apply_dns_override(&updated));
        assert!(!verge.dns_settings_for("two").enabled);
        assert!(verge.dns_settings_for("two").confirmation.is_none());
        assert!(verge.dns_settings_for("one").enabled);
        assert_eq!(verge.dns_settings_for("one").confirmation.as_deref(), Some("one"));
    }
}
