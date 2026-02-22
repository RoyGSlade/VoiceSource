use super::config::IrohAnonymityMode;

/// Lifecycle states exposed by the Step 1.1 node manager.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IrohNodeState {
    Stopped,
    Starting,
    Running,
    Stopping,
    Failed,
}

/// Health telemetry for runtime status and sovereignty enforcement counters.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IrohHealthSnapshot {
    pub state: IrohNodeState,
    pub active_relay: Option<String>,
    pub network_change_count: u64,
    pub policy_violation_count: u64,
    pub last_error: Option<String>,
    pub anonymity_mode: IrohAnonymityMode,
    pub i2p_router_ready: bool,
    pub local_proxy_addr: Option<String>,
    pub watchdog_state: Option<String>,
}

impl Default for IrohHealthSnapshot {
    fn default() -> Self {
        Self {
            state: IrohNodeState::Stopped,
            active_relay: None,
            network_change_count: 0,
            policy_violation_count: 0,
            last_error: None,
            anonymity_mode: IrohAnonymityMode::Disabled,
            i2p_router_ready: false,
            local_proxy_addr: None,
            watchdog_state: None,
        }
    }
}
