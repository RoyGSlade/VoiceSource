//! Phase 1 implementation: Iroh node lifecycle and relay sovereignty policy.

mod config;
mod error;
mod lifecycle;
mod telemetry;
mod transport;

pub use config::{IrohAnonymityConfig, IrohAnonymityMode, IrohNodeConfig, IrohRelayPinConfig};
pub use error::IrohNodeError;
pub use lifecycle::{IrohBootstrapInfo, IrohNodeManager};
pub use telemetry::{IrohHealthSnapshot, IrohNodeState};
pub use transport::{I2pTransportHandle, LocalProxyConfig, ProxyAuthToken};
