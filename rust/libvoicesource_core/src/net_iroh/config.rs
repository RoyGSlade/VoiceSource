use std::{env, net::Ipv4Addr, path::PathBuf};

/// Controls whether Iroh networking runs in standard mode or strict I2P-only relay mode.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IrohAnonymityMode {
    Disabled,
    I2pRelayOnly,
}

/// Relay trust pin configuration used by the vendored `iroh-relay` TLS client.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IrohRelayPinConfig {
    /// Optional absolute/relative path override for a DER-encoded relay root certificate.
    pub override_path: Option<PathBuf>,
    /// Optional env var override for relay root certificate path.
    pub override_path_env_var: Option<String>,
}

impl IrohRelayPinConfig {
    pub(crate) fn effective_override_path(&self) -> Option<PathBuf> {
        if let Some(env_key) = &self.override_path_env_var {
            if let Ok(raw_value) = env::var(env_key) {
                let trimmed = raw_value.trim();
                if !trimmed.is_empty() {
                    return Some(PathBuf::from(trimmed));
                }
            }
        }
        self.override_path.clone()
    }
}

impl Default for IrohRelayPinConfig {
    fn default() -> Self {
        Self {
            override_path: None,
            override_path_env_var: Some("VOICESOURCE_RELAY_ROOT_CERT_PATH".to_string()),
        }
    }
}

/// Extra transport controls for strict anonymity mode.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IrohAnonymityConfig {
    pub mode: IrohAnonymityMode,
    /// Numeric IPv4 bind target for local proxy.
    pub proxy_bind_ipv4: Ipv4Addr,
    /// Numeric IPv4 bind target for local SAM endpoint.
    pub sam_bind_ipv4: Ipv4Addr,
    pub sam_tcp_port: u16,
    pub sam_udp_port: u16,
    pub parent_pid: Option<u32>,
    pub heartbeat_timeout_secs: Option<u64>,
    pub watchdog_poll_interval_secs: u64,
    pub relay_pins: IrohRelayPinConfig,
}

impl Default for IrohAnonymityConfig {
    fn default() -> Self {
        Self {
            mode: IrohAnonymityMode::Disabled,
            proxy_bind_ipv4: Ipv4Addr::LOCALHOST,
            sam_bind_ipv4: Ipv4Addr::LOCALHOST,
            sam_tcp_port: 0,
            sam_udp_port: 0,
            parent_pid: None,
            heartbeat_timeout_secs: None,
            watchdog_poll_interval_secs: 2,
            relay_pins: IrohRelayPinConfig::default(),
        }
    }
}

/// Node configuration for Step 1.1 Iroh lifecycle control.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IrohNodeConfig {
    /// Explicit sovereign relay allowlist. Entries must be valid HTTPS URLs.
    pub relay_allowlist: Vec<String>,
    /// Enforces fail-closed startup when no valid relay URL is configured.
    pub require_relay: bool,
    /// Optional env var that overrides `relay_allowlist` with comma-separated relay URLs.
    pub relay_allowlist_env_var: Option<String>,
    /// ALPN protocol used by this node.
    pub alpn_protocol: String,
    /// Optional anonymity controls for transport hardening.
    pub anonymity: IrohAnonymityConfig,
}

impl IrohNodeConfig {
    pub(crate) fn effective_allowlist(&self) -> Vec<String> {
        if let Some(env_key) = &self.relay_allowlist_env_var {
            if let Ok(raw_value) = env::var(env_key) {
                if !raw_value.trim().is_empty() {
                    return raw_value
                        .split(',')
                        .map(str::trim)
                        .filter(|segment| !segment.is_empty())
                        .map(ToOwned::to_owned)
                        .collect();
                }
            }
        }

        self.relay_allowlist
            .iter()
            .map(String::as_str)
            .map(str::trim)
            .filter(|entry| !entry.is_empty())
            .map(ToOwned::to_owned)
            .collect()
    }

    pub(crate) fn effective_relay_pin_override_path(&self) -> Option<PathBuf> {
        self.anonymity.relay_pins.effective_override_path()
    }
}

impl Default for IrohNodeConfig {
    fn default() -> Self {
        Self {
            relay_allowlist: vec![],
            require_relay: true,
            relay_allowlist_env_var: Some("VOICESOURCE_IROH_RELAY_ALLOWLIST".to_string()),
            alpn_protocol: "voicesource/p1".to_string(),
            anonymity: IrohAnonymityConfig::default(),
        }
    }
}
