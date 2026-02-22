use libvoicesource_core::net_iroh::{
    IrohAnonymityConfig, IrohAnonymityMode, IrohNodeConfig, IrohNodeError, IrohNodeManager,
    IrohNodeState,
};
use std::net::Ipv4Addr;

fn config_with_allowlist() -> IrohNodeConfig {
    IrohNodeConfig {
        relay_allowlist: vec!["https://localhost:3340".to_string()],
        require_relay: false,
        relay_allowlist_env_var: None,
        alpn_protocol: "voicesource/test-step-1-1".to_string(),
        anonymity: IrohAnonymityConfig::default(),
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn lifecycle_start_bootstrap_stop() {
    let manager = IrohNodeManager::new(config_with_allowlist()).expect("manager should build");
    manager.start().expect("start should succeed");

    let bootstrap = manager.bootstrap().expect("bootstrap should succeed");
    assert!(!bootstrap.node_id.is_empty());

    assert_eq!(manager.state(), IrohNodeState::Running);
    manager.stop().expect("stop should succeed");
    assert_eq!(manager.state(), IrohNodeState::Stopped);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn start_when_already_running_returns_conflict() {
    let manager = IrohNodeManager::new(config_with_allowlist()).expect("manager should build");
    manager.start().expect("first start should succeed");

    let second_start = manager.start();
    assert!(
        matches!(second_start, Err(IrohNodeError::LifecycleConflict(_))),
        "expected lifecycle conflict, got: {second_start:?}"
    );

    manager.stop().expect("stop should succeed");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn bootstrap_when_stopped_returns_not_running() {
    let manager = IrohNodeManager::new(config_with_allowlist()).expect("manager should build");
    let bootstrap = manager.bootstrap();
    assert!(
        matches!(bootstrap, Err(IrohNodeError::NotRunning)),
        "expected NotRunning, got: {bootstrap:?}"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn network_change_hook_updates_telemetry() {
    let manager = IrohNodeManager::new(config_with_allowlist()).expect("manager should build");
    manager.start().expect("start should succeed");

    let before = manager.health().network_change_count;
    manager
        .notify_network_change()
        .expect("network change should succeed");
    let after = manager.health().network_change_count;

    assert_eq!(after, before + 1);

    manager.stop().expect("stop should succeed");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn unauthorized_relay_rejected_pre_bind() {
    let manager = IrohNodeManager::new(IrohNodeConfig {
        relay_allowlist: vec!["http://relay.example.com".to_string()],
        require_relay: true,
        relay_allowlist_env_var: None,
        alpn_protocol: "voicesource/test-step-1-1".to_string(),
        anonymity: IrohAnonymityConfig::default(),
    })
    .expect("manager should build");

    let start = manager.start();
    assert!(
        matches!(start, Err(IrohNodeError::InvalidRelayPolicy(_))),
        "expected InvalidRelayPolicy, got: {start:?}"
    );
    assert_eq!(manager.state(), IrohNodeState::Failed);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn empty_allowlist_with_required_relay_fails_closed() {
    let manager = IrohNodeManager::new(IrohNodeConfig {
        relay_allowlist: vec![],
        require_relay: true,
        relay_allowlist_env_var: None,
        alpn_protocol: "voicesource/test-step-1-1".to_string(),
        anonymity: IrohAnonymityConfig::default(),
    })
    .expect("manager should build");

    let start = manager.start();
    assert!(
        matches!(start, Err(IrohNodeError::InvalidRelayPolicy(_))),
        "expected InvalidRelayPolicy, got: {start:?}"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn stop_is_idempotent_or_explicit_not_running() {
    let manager = IrohNodeManager::new(config_with_allowlist()).expect("manager should build");
    manager.start().expect("start should succeed");
    manager.stop().expect("first stop should succeed");

    let second_stop = manager.stop();
    assert!(
        matches!(second_stop, Err(IrohNodeError::NotRunning)),
        "expected NotRunning, got: {second_stop:?}"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn anonymity_mode_requires_relay_enforcement() {
    let manager = IrohNodeManager::new(IrohNodeConfig {
        relay_allowlist: vec!["https://relay.example.i2p:443".to_string()],
        require_relay: false,
        relay_allowlist_env_var: None,
        alpn_protocol: "voicesource/test-step-1-1".to_string(),
        anonymity: IrohAnonymityConfig {
            mode: IrohAnonymityMode::I2pRelayOnly,
            ..IrohAnonymityConfig::default()
        },
    })
    .expect("manager should build");

    let start = manager.start();
    assert!(
        matches!(start, Err(IrohNodeError::I2pPolicyViolation(_))),
        "expected I2pPolicyViolation, got: {start:?}"
    );
    assert_eq!(manager.state(), IrohNodeState::Failed);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn anonymity_mode_rejects_non_i2p_relay_host() {
    let manager = IrohNodeManager::new(IrohNodeConfig {
        relay_allowlist: vec!["https://relay.example.com:443".to_string()],
        require_relay: true,
        relay_allowlist_env_var: None,
        alpn_protocol: "voicesource/test-step-1-1".to_string(),
        anonymity: IrohAnonymityConfig {
            mode: IrohAnonymityMode::I2pRelayOnly,
            ..IrohAnonymityConfig::default()
        },
    })
    .expect("manager should build");

    let start = manager.start();
    assert!(
        matches!(
            start,
            Err(IrohNodeError::I2pPolicyViolation(_)) | Err(IrohNodeError::InvalidRelayPolicy(_))
        ),
        "expected fail-closed empty allowlist error, got: {start:?}"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn anonymity_mode_rejects_empty_allowlist() {
    let manager = IrohNodeManager::new(IrohNodeConfig {
        relay_allowlist: vec![],
        require_relay: true,
        relay_allowlist_env_var: None,
        alpn_protocol: "voicesource/test-step-1-1".to_string(),
        anonymity: IrohAnonymityConfig {
            mode: IrohAnonymityMode::I2pRelayOnly,
            ..IrohAnonymityConfig::default()
        },
    })
    .expect("manager should build");

    let start = manager.start();
    assert!(
        matches!(
            start,
            Err(IrohNodeError::I2pPolicyViolation(_)) | Err(IrohNodeError::InvalidRelayPolicy(_))
        ),
        "expected fail-closed empty allowlist error, got: {start:?}"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn anonymity_mode_rejects_non_numeric_local_proxy_bind() {
    let manager = IrohNodeManager::new(IrohNodeConfig {
        relay_allowlist: vec!["https://relay.example.i2p:443".to_string()],
        require_relay: true,
        relay_allowlist_env_var: None,
        alpn_protocol: "voicesource/test-step-1-1".to_string(),
        anonymity: IrohAnonymityConfig {
            mode: IrohAnonymityMode::I2pRelayOnly,
            proxy_bind_ipv4: Ipv4Addr::new(127, 0, 0, 2),
            ..IrohAnonymityConfig::default()
        },
    })
    .expect("manager should build");

    let start = manager.start();
    assert!(
        matches!(start, Err(IrohNodeError::I2pPolicyViolation(_))),
        "expected I2pPolicyViolation, got: {start:?}"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn anonymity_mode_fails_closed_when_i2p_transport_unavailable() {
    let occupied = std::net::TcpListener::bind("127.0.0.1:0")
        .expect("should bind occupied test port for SAM TCP");
    let occupied_port = occupied
        .local_addr()
        .expect("occupied listener should expose local address")
        .port();

    let manager = IrohNodeManager::new(IrohNodeConfig {
        relay_allowlist: vec!["https://relay.example.i2p:443".to_string()],
        require_relay: true,
        relay_allowlist_env_var: None,
        alpn_protocol: "voicesource/test-step-1-1".to_string(),
        anonymity: IrohAnonymityConfig {
            mode: IrohAnonymityMode::I2pRelayOnly,
            sam_tcp_port: occupied_port,
            sam_udp_port: occupied_port,
            ..IrohAnonymityConfig::default()
        },
    })
    .expect("manager should build");

    let start = manager.start();
    assert!(
        matches!(
            start,
            Err(IrohNodeError::I2pUnavailable(_))
                | Err(IrohNodeError::IrohBind(_))
                | Err(IrohNodeError::LifecycleWatchdogExpired(_))
        ),
        "expected i2p startup failure, got: {start:?}"
    );
    assert_eq!(manager.state(), IrohNodeState::Failed);
}
