use crate::config::MixedPort;
use anyhow::Result;
use clash_verge_network::NetworkClient;
use std::string::String;
use sysproxy::Sysproxy;

pub use clash_verge_network::HttpResponse;

#[derive(Debug, Clone, Copy)]
pub enum ProxyType {
    None,
    Localhost,
    System,
}

pub struct NetworkManager;

impl NetworkManager {
    pub const fn new() -> Self {
        Self
    }

    async fn proxy_url(proxy_type: ProxyType) -> Option<String> {
        match proxy_type {
            ProxyType::None => None,
            ProxyType::Localhost => {
                let port = MixedPort::desired().await;
                Some(format!("http://127.0.0.1:{port}"))
            }
            ProxyType::System => {
                if let Ok(p @ Sysproxy { enable: true, .. }) = Sysproxy::get_system_proxy() {
                    Some(format!("http://{}:{}", p.host, p.port))
                } else {
                    None
                }
            }
        }
    }

    async fn create_client(
        &self,
        proxy_type: ProxyType,
        timeout_secs: Option<u64>,
        user_agent: Option<String>,
        accept_invalid_certs: bool,
    ) -> Result<NetworkClient> {
        let user_agent = user_agent.or_else(|| Some(format!("clash-verge/v{}", env!("CARGO_PKG_VERSION"))));
        NetworkClient::builder()
            .proxy(Self::proxy_url(proxy_type).await)
            .user_agent(user_agent)
            .timeout_secs(timeout_secs)
            .accept_invalid_certs(accept_invalid_certs)
            .build()
    }

    pub async fn get(
        &self,
        url: &str,
        proxy_type: ProxyType,
        timeout_secs: Option<u64>,
        user_agent: Option<String>,
        accept_invalid_certs: bool,
    ) -> Result<HttpResponse> {
        self.create_client(proxy_type, timeout_secs, user_agent, accept_invalid_certs)
            .await?
            .get(url)
            .await
    }

    pub async fn get_bytes(
        &self,
        url: &str,
        proxy_type: ProxyType,
        stall_secs: u64,
        max_bytes: usize,
        on_chunk: &(dyn Fn(usize, Option<u64>) + Sync),
    ) -> Result<Vec<u8>> {
        let user_agent = format!("clash-verge/v{}", env!("CARGO_PKG_VERSION"));
        self.create_client(proxy_type, None, Some(user_agent), false)
            .await?
            .get_bytes(url, stall_secs, max_bytes, on_chunk)
            .await
    }
}
