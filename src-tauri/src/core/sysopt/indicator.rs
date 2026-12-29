#[derive(Clone, Copy)]
pub(super) enum ProxyTarget<'a> {
    Global { host: &'a str, port: u16 },
    Pac { url: &'a str },
}

impl ProxyTarget<'_> {
    pub(super) fn indicator(self, configured: bool, observed: Option<(bool, Self)>) -> bool {
        observed.map_or(configured, |(enabled, endpoint)| enabled && self.matches(endpoint))
    }

    fn matches(self, other: Self) -> bool {
        match (self, other) {
            (
                Self::Global { host, port },
                Self::Global {
                    host: observed_host,
                    port: observed_port,
                },
            ) => {
                port == observed_port && (host == observed_host || (host == "0.0.0.0" && observed_host == "127.0.0.1"))
            }
            (Self::Pac { url }, Self::Pac { url: observed }) => url == observed,
            _ => false,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::ProxyTarget;

    #[test]
    fn external_proxy_replacement_clears_checkbox_and_next_toggle_enables() {
        let target = ProxyTarget::Global {
            host: "127.0.0.1",
            port: 7897,
        };
        let foreign = ProxyTarget::Global {
            host: "127.0.0.1",
            port: 12345,
        };
        assert!(target.indicator(true, Some((true, target))));
        let replaced = target.indicator(true, Some((true, foreign)));
        assert!(!replaced);
        let requested = !replaced;
        assert!(requested);
        assert!(!target.indicator(true, Some((false, target))));
    }

    #[test]
    fn actual_proxy_is_active_even_if_saved_preference_is_off() {
        let target = ProxyTarget::Global {
            host: "127.0.0.1",
            port: 7897,
        };
        assert!(target.indicator(false, Some((true, target))));
    }

    #[test]
    fn failed_read_falls_back_to_existing_toggle_behavior() {
        let target = ProxyTarget::Global {
            host: "127.0.0.1",
            port: 7897,
        };
        assert!(target.indicator(true, None));
        assert!(!target.indicator(false, None));
    }

    #[test]
    fn pac_indicator_matches_only_the_embedded_pac_url() {
        let target = ProxyTarget::Pac {
            url: "http://127.0.0.1:5000/commands/pac",
        };
        let foreign = ProxyTarget::Pac {
            url: "http://127.0.0.1:5001/commands/pac",
        };
        assert!(target.indicator(true, Some((true, target))));
        assert!(!target.indicator(true, Some((true, foreign))));
        assert!(!target.indicator(true, Some((false, target))));
    }

    #[test]
    fn loopback_normalization_keeps_existing_proxy_active() {
        let target = ProxyTarget::Global {
            host: "0.0.0.0",
            port: 7897,
        };
        assert!(target.indicator(
            true,
            Some((
                true,
                ProxyTarget::Global {
                    host: "127.0.0.1",
                    port: 7897
                }
            ))
        ));
        assert!(!target.indicator(
            true,
            Some((
                true,
                ProxyTarget::Global {
                    host: "127.0.0.1",
                    port: 7898
                }
            ))
        ));
    }
}
