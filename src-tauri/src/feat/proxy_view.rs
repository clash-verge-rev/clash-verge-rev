mod groups;

use clash_verge_proxy_view::{
    DelayHistory, ProviderSnapshot, ProxyCapabilities, ProxyProviderVehicleType, ProxySnapshot, ProxySubscriptionInfo,
    ProxyViewInput, ProxyViewV1,
};
use serde_yaml_ng::Mapping;
use std::future::Future;
use tauri_plugin_mihomo::{
    Result,
    models::{Proxies, Proxy, ProxyProvider, ProxyProviders, ProxyType, VehicleType},
};

pub(crate) async fn load_proxy_view(
    config: Option<&Mapping>,
    proxies: impl Future<Output = Result<Proxies>>,
    providers: impl Future<Output = Result<ProxyProviders>>,
) -> Result<ProxyViewV1> {
    let (runtime_group_order, group_scopes) = groups::runtime_groups(config);
    let (proxies, providers) = tokio::join!(proxies, providers);
    let proxies = proxies?;

    Ok(ProxyViewInput {
        runtime_group_order,
        group_scopes,
        proxies: proxies
            .proxies
            .into_iter()
            .map(|(name, proxy)| (name.into(), proxy_snapshot(proxy)))
            .collect(),
        providers: providers.ok().map(|providers| {
            providers
                .providers
                .into_iter()
                .filter_map(|(name, provider)| provider_snapshot(provider).map(|snapshot| (name.into(), snapshot)))
                .collect()
        }),
    }
    .into_view())
}

fn proxy_snapshot(proxy: Proxy) -> ProxySnapshot {
    ProxySnapshot {
        dialer_proxy: (!proxy.dialer_proxy.is_empty()).then(|| proxy.dialer_proxy.into()),
        name: proxy.name.into(),
        proxy_type: match proxy.proxy_type {
            ProxyType::Unknown(value) => value.into(),
            proxy_type => proxy_type.as_str().into(),
        },
        all: proxy.all.map(|all| all.into_iter().map(Into::into).collect()),
        fixed: proxy.fixed.map(Into::into),
        hidden: proxy.hidden,
        icon: proxy.icon.map(Into::into),
        now: proxy.now.map(Into::into),
        test_url: proxy.test_url.map(Into::into),
        id: proxy.id.map(Into::into),
        history: proxy
            .history
            .into_iter()
            .map(|entry| DelayHistory {
                time: entry.time.into(),
                delay: entry.delay,
            })
            .collect(),
        capabilities: ProxyCapabilities {
            udp: proxy.udp,
            xudp: proxy.xudp,
            tfo: proxy.tfo,
            mptcp: proxy.mptcp,
            smux: proxy.smux,
        },
    }
}

fn provider_snapshot(provider: ProxyProvider) -> Option<ProviderSnapshot> {
    let vehicle_type = match provider.vehicle_type {
        VehicleType::HTTP => ProxyProviderVehicleType::Http,
        VehicleType::File => ProxyProviderVehicleType::File,
        VehicleType::Inline => ProxyProviderVehicleType::Inline,
        _ => return None,
    };

    Some(ProviderSnapshot {
        vehicle_type,
        proxies: provider.proxies.into_iter().map(proxy_snapshot).collect(),
        updated_at: provider.updated_at.map(Into::into),
        subscription_info: provider.subscription_info.map(|info| ProxySubscriptionInfo {
            upload: info.upload,
            download: info.download,
            total: info.total,
            expire: info.expire,
        }),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use clash_verge_proxy_view::{
        ProxyMemberRef, ProxyMemberUnresolvedReason, ProxyNodeSource, ProxyViewProviderState,
    };
    use std::future::ready;
    use tauri_plugin_mihomo::Error;

    #[tokio::test]
    async fn preserves_scoped_members_and_global_when_providers_are_unavailable() -> anyhow::Result<()> {
        let config = serde_yaml_ng::from_str(
            "proxy-providers: {z: {}, a: {}}\n\
             proxy-groups:\n\
             - {name: GLOBAL}\n\
             - {name: Select, use: [a]}\n\
             - {name: Another}\n\
             - {name: Select, use: [a], include-all-providers: true, exclude-type: Direct}",
        )?;
        let proxies = r#"{"proxies":{
            "GLOBAL":{"type":"Selector","all":["Select"]},
            "Select":{"type":"Selector","all":["shared"]},
            "Another":{"type":"Selector","all":[]}
        }}"#;
        let providers = serde_json::from_str(
            r#"{"providers":{
                "a":{"vehicleType":"HTTP","proxies":[{"name":"shared","type":"Direct"}]},
                "z":{"vehicleType":"File","proxies":[{"name":"shared","type":"Shadowsocks"}]}
            }}"#,
        )?;

        let available = load_proxy_view(
            Some(&config),
            ready(Ok(serde_json::from_str(proxies)?)),
            ready(Ok(providers)),
        )
        .await?;
        let unavailable = load_proxy_view(
            Some(&config),
            ready(Ok(serde_json::from_str(proxies)?)),
            ready(Err(Error::FailedResponse("providers unavailable".into()))),
        )
        .await?;

        for view in [&available, &unavailable] {
            assert_eq!(
                view.global.as_ref().map(|global| global.members.as_slice()),
                Some([ProxyMemberRef::Group { name: "Select".into() }].as_slice())
            );
            assert_eq!(view.groups.len(), 2);
            assert_eq!(view.groups[1].name.as_str(), "Another");
            assert_eq!(view.groups[0].name.as_str(), "Select");
        }

        assert_eq!(available.provider_state, ProxyViewProviderState::Ready);
        let [ProxyMemberRef::Node { record_id, .. }] = available.groups[0].members.as_slice() else {
            anyhow::bail!("expected the scoped provider member");
        };
        assert_eq!(
            available.records.get(record_id).map(|record| &record.source),
            Some(&ProxyNodeSource::Provider {
                provider_name: "z".into(),
                proxy_name: "shared".into(),
            })
        );
        assert_eq!(unavailable.provider_state, ProxyViewProviderState::Unavailable);
        assert_eq!(
            unavailable.groups[0].members,
            [ProxyMemberRef::Unresolved {
                name: "shared".into(),
                reason: ProxyMemberUnresolvedReason::ProviderUnavailable,
            }]
        );
        Ok(())
    }
}
