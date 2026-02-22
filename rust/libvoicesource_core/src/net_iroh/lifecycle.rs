use super::config::{IrohAnonymityMode, IrohNodeConfig};
use super::error::IrohNodeError;
use super::telemetry::{IrohHealthSnapshot, IrohNodeState};
use super::transport::{start_transport, I2pTransportHandle};
use iroh::{Endpoint, RelayMap, RelayMode, RelayUrl};
use std::collections::BTreeSet;
use std::future::Future;
use std::net::Ipv4Addr;
use std::sync::Mutex;
use std::time::SystemTime;
use tokio::runtime::{Builder as RuntimeBuilder, Handle, Runtime};
use tracing::{debug, error, info, warn};

/// Bootstrap metadata used by downstream phases.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IrohBootstrapInfo {
    pub node_id: String,
    pub relay_urls: Vec<String>,
    pub listen_addrs: Vec<String>,
    pub started_at: SystemTime,
}

#[derive(Debug, Default)]
struct IrohNodeInner {
    endpoint: Option<Endpoint>,
    transport: Option<I2pTransportHandle>,
    started_at: Option<SystemTime>,
    relay_allowlist: BTreeSet<String>,
    health: IrohHealthSnapshot,
}

#[derive(Debug)]
enum RuntimeDriver {
    Borrowed(Handle),
    Owned(Runtime),
}

impl RuntimeDriver {
    fn build() -> Result<Self, IrohNodeError> {
        if let Ok(handle) = Handle::try_current() {
            return Ok(Self::Borrowed(handle));
        }

        let runtime = RuntimeBuilder::new_multi_thread()
            .enable_all()
            .worker_threads(1)
            .thread_name("voicesource-iroh")
            .build()
            .map_err(|error| IrohNodeError::IrohRuntime(error.to_string()))?;
        Ok(Self::Owned(runtime))
    }

    fn block_on<F, T>(&self, future: F) -> T
    where
        F: Future<Output = T>,
    {
        match self {
            Self::Borrowed(handle) => {
                if Handle::try_current().is_ok() {
                    tokio::task::block_in_place(|| handle.block_on(future))
                } else {
                    handle.block_on(future)
                }
            }
            Self::Owned(runtime) => {
                if let Ok(handle) = Handle::try_current() {
                    tokio::task::block_in_place(|| handle.block_on(future))
                } else {
                    runtime.block_on(future)
                }
            }
        }
    }
}

/// Lifecycle owner for Step 1.1 Iroh node operations.
pub struct IrohNodeManager {
    config: IrohNodeConfig,
    runtime: RuntimeDriver,
    inner: Mutex<IrohNodeInner>,
}

impl IrohNodeManager {
    pub fn new(config: IrohNodeConfig) -> Result<Self, IrohNodeError> {
        if config.alpn_protocol.trim().is_empty() {
            return Err(IrohNodeError::IrohRuntime(
                "alpn_protocol cannot be empty".to_string(),
            ));
        }

        let runtime = RuntimeDriver::build()?;

        Ok(Self {
            config,
            runtime,
            inner: Mutex::new(IrohNodeInner::default()),
        })
    }

    pub fn start(&self) -> Result<(), IrohNodeError> {
        {
            let mut inner = self
                .inner
                .lock()
                .map_err(|_| IrohNodeError::IrohRuntime("node lock poisoned".to_string()))?;
            if matches!(
                inner.health.state,
                IrohNodeState::Running | IrohNodeState::Starting
            ) {
                return Err(IrohNodeError::LifecycleConflict(
                    "start called while node is already active",
                ));
            }
            if matches!(inner.health.state, IrohNodeState::Stopping) {
                return Err(IrohNodeError::LifecycleConflict(
                    "start called while node is stopping",
                ));
            }

            inner.health.state = IrohNodeState::Starting;
            inner.health.last_error = None;
            inner.health.anonymity_mode = self.config.anonymity.mode;
        }

        let allowlist = match self.resolve_allowlist() {
            Ok(relays) => relays,
            Err(error) => {
                self.transition_to_failed(&error, false)?;
                return Err(error);
            }
        };

        if let Err(error) = self.enforce_anonymity_policy(&allowlist) {
            self.transition_to_failed(&error, true)?;
            return Err(error);
        }
        self.configure_relay_pin_override_env();

        let allowlist_set = allowlist
            .iter()
            .map(ToString::to_string)
            .collect::<BTreeSet<_>>();
        let relay_mode = self.relay_mode_from_allowlist(&allowlist);
        let alpn_protocol = self.config.alpn_protocol.clone().into_bytes();

        let transport = if self.config.anonymity.mode == IrohAnonymityMode::I2pRelayOnly {
            match start_transport(&self.config.anonymity, &allowlist) {
                Ok(transport) => Some(transport),
                Err(error) => {
                    self.transition_to_failed(&error, false)?;
                    return Err(error);
                }
            }
        } else {
            None
        };

        let proxy_url = match transport.as_ref() {
            Some(transport) => Some(transport.proxy_url()?),
            None => None,
        };
        let redacted_proxy = transport.as_ref().map(|handle| handle.redacted_proxy_url());
        if let Some(handle) = transport.as_ref() {
            handle.heartbeat();
        }

        let endpoint = match self.run_in_runtime(async move {
            let mut builder = Endpoint::builder()
                .alpns(vec![alpn_protocol])
                .relay_mode(relay_mode);
            if let Some(proxy_url) = proxy_url {
                // Phase 1 is relay-only over I2P proxy; direct QUIC/IP transports stay disabled.
                builder = builder.clear_ip_transports().proxy_url(proxy_url);
            }
            builder.bind().await
        }) {
            Ok(endpoint) => endpoint,
            Err(error) => {
                if let Some(mut handle) = transport {
                    handle.stop();
                }
                let bind_error = IrohNodeError::IrohBind(error.to_string());
                self.transition_to_failed(&bind_error, false)?;
                return Err(bind_error);
            }
        };

        let active_relay = match self.validate_endpoint_relays(&endpoint, &allowlist_set) {
            Ok(active_relay) => active_relay,
            Err(error) => {
                self.close_endpoint(endpoint.clone());
                if let Some(mut handle) = transport {
                    handle.stop();
                }
                self.transition_to_failed(&error, true)?;
                return Err(error);
            }
        };

        let started_at = SystemTime::now();
        {
            let mut inner = self
                .inner
                .lock()
                .map_err(|_| IrohNodeError::IrohRuntime("node lock poisoned".to_string()))?;
            inner.endpoint = Some(endpoint);
            inner.transport = transport;
            inner.started_at = Some(started_at);
            inner.relay_allowlist = allowlist_set;
            inner.health.state = IrohNodeState::Running;
            inner.health.active_relay = active_relay;
            inner.health.last_error = None;
            inner.health.i2p_router_ready = inner.transport.is_some();
            inner.health.local_proxy_addr = redacted_proxy;
            inner.health.watchdog_state = inner.transport.as_ref().map(|t| t.watchdog_state());
        }

        info!("iroh node started");
        Ok(())
    }

    pub fn bootstrap(&self) -> Result<IrohBootstrapInfo, IrohNodeError> {
        let (endpoint, started_at, allowlist) = {
            let inner = self
                .inner
                .lock()
                .map_err(|_| IrohNodeError::IrohRuntime("node lock poisoned".to_string()))?;
            if inner.health.state != IrohNodeState::Running {
                return Err(IrohNodeError::NotRunning);
            }

            let endpoint = inner.endpoint.clone().ok_or(IrohNodeError::NotRunning)?;
            let started_at = inner.started_at.ok_or(IrohNodeError::NotRunning)?;
            (endpoint, started_at, inner.relay_allowlist.clone())
        };

        let addr = endpoint.addr();
        let relay_urls = addr
            .relay_urls()
            .map(ToString::to_string)
            .collect::<Vec<_>>();
        let active_relay = relay_urls.first().cloned();
        if !allowlist.is_empty() {
            for relay_url in &relay_urls {
                if !allowlist.contains(relay_url) {
                    let error = IrohNodeError::UnauthorizedRelay(relay_url.clone());
                    self.close_endpoint(endpoint.clone());
                    self.transition_to_failed(&error, true)?;
                    return Err(error);
                }
            }
        }

        let listen_addrs = endpoint
            .bound_sockets()
            .into_iter()
            .map(|socket_addr| socket_addr.to_string())
            .collect::<Vec<_>>();

        {
            let mut inner = self
                .inner
                .lock()
                .map_err(|_| IrohNodeError::IrohRuntime("node lock poisoned".to_string()))?;
            inner.health.active_relay = active_relay.clone();
            if let Some(transport) = inner.transport.as_ref() {
                transport.heartbeat();
                inner.health.watchdog_state = Some(transport.watchdog_state());
            }
        }

        Ok(IrohBootstrapInfo {
            node_id: endpoint.id().to_string(),
            relay_urls,
            listen_addrs,
            started_at,
        })
    }

    pub fn notify_network_change(&self) -> Result<(), IrohNodeError> {
        let (endpoint, allowlist) = {
            let inner = self
                .inner
                .lock()
                .map_err(|_| IrohNodeError::IrohRuntime("node lock poisoned".to_string()))?;
            if inner.health.state != IrohNodeState::Running {
                return Err(IrohNodeError::NotRunning);
            }

            let endpoint = inner.endpoint.clone().ok_or(IrohNodeError::NotRunning)?;
            (endpoint, inner.relay_allowlist.clone())
        };

        self.run_in_runtime(async {
            let _ = endpoint.network_change().await;
        });

        let active_relay = match self.validate_endpoint_relays(&endpoint, &allowlist) {
            Ok(active_relay) => active_relay,
            Err(error) => {
                self.close_endpoint(endpoint);
                self.transition_to_failed(&error, true)?;
                return Err(error);
            }
        };

        {
            let mut inner = self
                .inner
                .lock()
                .map_err(|_| IrohNodeError::IrohRuntime("node lock poisoned".to_string()))?;
            inner.health.network_change_count += 1;
            inner.health.active_relay = active_relay;
            if let Some(transport) = inner.transport.as_ref() {
                transport.heartbeat();
                inner.health.watchdog_state = Some(transport.watchdog_state());
            }
        }
        debug!("network change hook completed");
        Ok(())
    }

    pub fn notify_watchdog_heartbeat(&self) -> Result<(), IrohNodeError> {
        let mut inner = self
            .inner
            .lock()
            .map_err(|_| IrohNodeError::IrohRuntime("node lock poisoned".to_string()))?;
        if inner.health.state != IrohNodeState::Running {
            return Err(IrohNodeError::NotRunning);
        }
        if let Some(transport) = inner.transport.as_ref() {
            transport.heartbeat();
            inner.health.watchdog_state = Some(transport.watchdog_state());
        }
        Ok(())
    }

    pub fn health(&self) -> IrohHealthSnapshot {
        self.inner
            .lock()
            .map(|inner| inner.health.clone())
            .unwrap_or_else(|_| IrohHealthSnapshot {
                state: IrohNodeState::Failed,
                last_error: Some("node lock poisoned".to_string()),
                ..IrohHealthSnapshot::default()
            })
    }

    pub fn state(&self) -> IrohNodeState {
        self.health().state
    }

    pub fn stop(&self) -> Result<(), IrohNodeError> {
        let (endpoint, transport) = {
            let mut inner = self
                .inner
                .lock()
                .map_err(|_| IrohNodeError::IrohRuntime("node lock poisoned".to_string()))?;
            if inner.health.state == IrohNodeState::Stopped
                || (inner.endpoint.is_none() && inner.transport.is_none())
            {
                return Err(IrohNodeError::NotRunning);
            }
            if inner.health.state == IrohNodeState::Stopping {
                return Err(IrohNodeError::LifecycleConflict(
                    "stop called while node is already stopping",
                ));
            }

            inner.health.state = IrohNodeState::Stopping;
            (inner.endpoint.take(), inner.transport.take())
        };

        if let Some(endpoint) = endpoint {
            self.run_in_runtime(async {
                let _ = endpoint.close().await;
            });
        }
        if let Some(mut transport) = transport {
            transport.stop();
        }

        {
            let mut inner = self
                .inner
                .lock()
                .map_err(|_| IrohNodeError::IrohRuntime("node lock poisoned".to_string()))?;
            inner.started_at = None;
            inner.relay_allowlist.clear();
            inner.health.state = IrohNodeState::Stopped;
            inner.health.active_relay = None;
            inner.health.last_error = None;
            inner.health.i2p_router_ready = false;
            inner.health.local_proxy_addr = None;
            inner.health.watchdog_state = None;
        }
        info!("iroh node stopped");
        Ok(())
    }

    fn resolve_allowlist(&self) -> Result<Vec<RelayUrl>, IrohNodeError> {
        let mut unique_urls = vec![];
        let mut seen = BTreeSet::new();
        for relay_raw in self.config.effective_allowlist() {
            if !relay_raw.to_ascii_lowercase().starts_with("https://") {
                return Err(IrohNodeError::InvalidRelayPolicy(format!(
                    "relay url must use https: {relay_raw}"
                )));
            }

            let relay_url = relay_raw.parse::<RelayUrl>().map_err(|error| {
                IrohNodeError::InvalidRelayPolicy(format!(
                    "failed to parse relay url `{relay_raw}`: {error}"
                ))
            })?;

            let relay_as_string = relay_url.to_string();
            if seen.insert(relay_as_string) {
                unique_urls.push(relay_url);
            }
        }

        if self.config.require_relay && unique_urls.is_empty() {
            return Err(IrohNodeError::InvalidRelayPolicy(
                "relay allowlist is empty while require_relay is true".to_string(),
            ));
        }

        Ok(unique_urls)
    }

    fn relay_mode_from_allowlist(&self, allowlist: &[RelayUrl]) -> RelayMode {
        if allowlist.is_empty() {
            return RelayMode::Disabled;
        }

        let relay_map = allowlist.iter().cloned().collect::<RelayMap>();
        RelayMode::Custom(relay_map)
    }

    fn enforce_anonymity_policy(&self, allowlist: &[RelayUrl]) -> Result<(), IrohNodeError> {
        if self.config.anonymity.mode != IrohAnonymityMode::I2pRelayOnly {
            return Ok(());
        }
        if !self.config.require_relay {
            return Err(IrohNodeError::I2pPolicyViolation(
                "require_relay must remain true in i2p relay-only mode".to_string(),
            ));
        }
        if allowlist.is_empty() {
            return Err(IrohNodeError::I2pPolicyViolation(
                "relay allowlist cannot be empty in i2p relay-only mode".to_string(),
            ));
        }
        if self.config.anonymity.proxy_bind_ipv4 != Ipv4Addr::LOCALHOST {
            return Err(IrohNodeError::I2pPolicyViolation(
                "proxy_bind_ipv4 must be numeric 127.0.0.1".to_string(),
            ));
        }
        if self.config.anonymity.sam_bind_ipv4 != Ipv4Addr::LOCALHOST {
            return Err(IrohNodeError::I2pPolicyViolation(
                "sam_bind_ipv4 must be numeric 127.0.0.1".to_string(),
            ));
        }
        for relay in allowlist {
            let host = relay.host_str().ok_or_else(|| {
                IrohNodeError::I2pPolicyViolation(format!("relay URL has no host: {relay}"))
            })?;
            if host.eq_ignore_ascii_case("localhost")
                || !host.to_ascii_lowercase().ends_with(".i2p")
            {
                return Err(IrohNodeError::I2pPolicyViolation(format!(
                    "relay host must use .i2p in anonymity mode: {host}"
                )));
            }
        }
        Ok(())
    }

    fn configure_relay_pin_override_env(&self) {
        if self.config.anonymity.mode != IrohAnonymityMode::I2pRelayOnly {
            return;
        }
        if let Some(path) = self.config.effective_relay_pin_override_path() {
            let key = self
                .config
                .anonymity
                .relay_pins
                .override_path_env_var
                .as_deref()
                .unwrap_or("VOICESOURCE_RELAY_ROOT_CERT_PATH");
            std::env::set_var(key, path);
        }
    }

    fn validate_endpoint_relays(
        &self,
        endpoint: &Endpoint,
        allowlist: &BTreeSet<String>,
    ) -> Result<Option<String>, IrohNodeError> {
        let relay_urls = endpoint
            .addr()
            .relay_urls()
            .map(ToString::to_string)
            .collect::<Vec<_>>();

        if allowlist.is_empty() {
            return Ok(relay_urls.first().cloned());
        }

        for relay_url in &relay_urls {
            if !allowlist.contains(relay_url) {
                warn!("relay policy violation detected: {relay_url}");
                return Err(IrohNodeError::UnauthorizedRelay(relay_url.clone()));
            }
        }

        Ok(relay_urls.first().cloned())
    }

    fn transition_to_failed(
        &self,
        error: &IrohNodeError,
        policy_violation: bool,
    ) -> Result<(), IrohNodeError> {
        let (endpoint, transport) = {
            let mut inner = self
                .inner
                .lock()
                .map_err(|_| IrohNodeError::IrohRuntime("node lock poisoned".to_string()))?;
            let endpoint = inner.endpoint.take();
            let transport = inner.transport.take();
            inner.started_at = None;
            inner.health.state = IrohNodeState::Failed;
            inner.health.active_relay = None;
            inner.health.last_error = Some(Self::sanitize_error_for_health(&error.to_string()));
            inner.health.i2p_router_ready = false;
            inner.health.local_proxy_addr = None;
            inner.health.watchdog_state = None;
            if policy_violation {
                inner.health.policy_violation_count += 1;
            }
            (endpoint, transport)
        };

        if let Some(endpoint) = endpoint {
            self.close_endpoint(endpoint);
        }
        if let Some(mut transport) = transport {
            transport.stop();
        }
        error!("iroh node entered failed state: {error}");
        Ok(())
    }

    fn sanitize_error_for_health(raw: &str) -> String {
        let needle = "http://citadel:";
        let mut sanitized = raw.to_string();
        while let Some(start) = sanitized.find(needle) {
            let token_start = start + needle.len();
            let Some(at_index_rel) = sanitized[token_start..].find('@') else {
                break;
            };
            let at_index = token_start + at_index_rel;
            sanitized.replace_range(token_start..at_index, "***");
        }
        sanitized
    }

    fn close_endpoint(&self, endpoint: Endpoint) {
        self.run_in_runtime(async move {
            let _ = endpoint.close().await;
        });
    }

    fn run_in_runtime<F, T>(&self, future: F) -> T
    where
        F: Future<Output = T>,
    {
        self.runtime.block_on(future)
    }
}
