use thiserror::Error;

/// Error variants for the Step 1.1 Iroh lifecycle API.
#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum IrohNodeError {
    #[error("invalid relay policy: {0}")]
    InvalidRelayPolicy(String),
    #[error("unauthorized relay: {0}")]
    UnauthorizedRelay(String),
    #[error("lifecycle conflict: {0}")]
    LifecycleConflict(&'static str),
    #[error("node is not running")]
    NotRunning,
    #[error("failed to bind iroh endpoint: {0}")]
    IrohBind(String),
    #[error("iroh runtime error: {0}")]
    IrohRuntime(String),
    #[error("i2p unavailable: {0}")]
    I2pUnavailable(String),
    #[error("i2p policy violation: {0}")]
    I2pPolicyViolation(String),
    #[error("i2p proxy authentication error: {0}")]
    I2pProxyAuth(String),
    #[error("watchdog timeout: {0}")]
    LifecycleWatchdogExpired(String),
}
