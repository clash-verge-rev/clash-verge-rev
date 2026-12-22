use reqwest::Client;

use crate::utils::classify_restricted_status;

use super::UnlockItem;

pub(crate) const MUSE_AI_NAME: &str = "Muse AI";

const MUSE_URL: &str = "https://muse.ai";

const AYMH_ERROR_MARKERS: &[&str] = &["Sorry, something went wrong", "static.facebook.com/images/logos"];

pub(super) async fn check_muse_ai(client: &Client) -> UnlockItem {
    // Querying a generic third-party domain (e.g. www.cloudflare.com/cdn-cgi/trace) would report
    // that domain's proxy group rather than muse.ai's actual exit in Rule mode, so leave region as None.
    let Ok(response) = client.get(MUSE_URL).send().await else {
        return UnlockItem::checked(MUSE_AI_NAME, "Failed (Network Connection)", None);
    };

    let status = response.status();
    let landed_on_aymh = response.url().host_str() == Some("auth.muse.ai");
    let body = response.text().await.unwrap_or_default();

    let behind_anti_bot = landed_on_aymh || AYMH_ERROR_MARKERS.iter().any(|marker| body.contains(marker));

    let result = if behind_anti_bot {
        "Risky"
    } else if status.is_success() {
        "Yes"
    } else {
        classify_restricted_status(status).unwrap_or("Failed")
    };

    UnlockItem::checked(MUSE_AI_NAME, result, None)
}
