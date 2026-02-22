use super::{
    config::{IrohAnonymityConfig, IrohAnonymityMode},
    error::IrohNodeError,
};
use base64::{
    engine::general_purpose::{STANDARD, STANDARD_NO_PAD, URL_SAFE, URL_SAFE_NO_PAD},
    Engine as _,
};
use emissary_core::{router::Router, Config as EmissaryConfig, Ntcp2Config, SamConfig};
use emissary_util::runtime::tokio::Runtime as EmissaryRuntime;
use iroh::RelayUrl;
use rand::{distributions::Alphanumeric, Rng};
use std::{
    collections::BTreeSet,
    fmt,
    net::{IpAddr, SocketAddr},
    sync::atomic::{AtomicU64, Ordering},
    sync::{mpsc as std_mpsc, Arc, Mutex},
    thread,
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use tokio::{
    io::{copy_bidirectional, AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    sync::mpsc,
    time::MissedTickBehavior,
};
use tracing::{debug, warn};
use url::Url;
use yosemite::{style, Session, SessionOptions, StreamOptions};

const DEFAULT_PROXY_USER: &str = "citadel";
const MAX_HTTP_HEAD_BYTES: usize = 16 * 1024;

static PROXY_AUTH_FAILURES: AtomicU64 = AtomicU64::new(0);
static PROXY_ALLOWLIST_DENIALS: AtomicU64 = AtomicU64::new(0);
static I2P_TRANSPORT_STARTUP_FAILURES: AtomicU64 = AtomicU64::new(0);
static WATCHDOG_PARENT_DEAD_SHUTDOWNS: AtomicU64 = AtomicU64::new(0);
static WATCHDOG_HEARTBEAT_TIMEOUT_SHUTDOWNS: AtomicU64 = AtomicU64::new(0);

#[derive(Clone, PartialEq, Eq)]
pub struct ProxyAuthToken(String);

impl ProxyAuthToken {
    fn generate() -> Self {
        let value = rand::thread_rng()
            .sample_iter(&Alphanumeric)
            .take(48)
            .map(char::from)
            .collect();
        Self(value)
    }

    fn as_str(&self) -> &str {
        &self.0
    }
}

impl fmt::Debug for ProxyAuthToken {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("***")
    }
}

impl fmt::Display for ProxyAuthToken {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("***")
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct LocalProxyConfig {
    bind_addr: SocketAddr,
    username: String,
    token: ProxyAuthToken,
}

impl LocalProxyConfig {
    fn new(bind_addr: SocketAddr, token: ProxyAuthToken) -> Self {
        Self {
            bind_addr,
            username: DEFAULT_PROXY_USER.to_string(),
            token,
        }
    }

    pub fn bind_addr(&self) -> SocketAddr {
        self.bind_addr
    }

    pub fn proxy_url(&self) -> Result<Url, IrohNodeError> {
        Url::parse(&format!(
            "http://{}:{}@{}:{}",
            self.username,
            self.token.as_str(),
            self.bind_addr.ip(),
            self.bind_addr.port()
        ))
        .map_err(|error| IrohNodeError::I2pProxyAuth(format!("invalid proxy url: {error}")))
    }

    pub fn redacted_proxy_url(&self) -> String {
        format!(
            "http://{}:{}@{}:{}",
            self.username,
            "***",
            self.bind_addr.ip(),
            self.bind_addr.port()
        )
    }

    fn username(&self) -> &str {
        &self.username
    }

    fn token(&self) -> &ProxyAuthToken {
        &self.token
    }
}

impl fmt::Debug for LocalProxyConfig {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("LocalProxyConfig")
            .field("proxy_url", &self.redacted_proxy_url())
            .finish()
    }
}

#[derive(Debug)]
enum TransportCommand {
    Stop,
    Heartbeat,
}

#[derive(Debug)]
struct TransportReady {
    local_proxy_addr: SocketAddr,
}

#[derive(Debug)]
struct ParsedConnectRequest {
    target_host: String,
    target_port: u16,
    proxy_authorization: Option<String>,
}

#[derive(Debug)]
pub struct I2pTransportHandle {
    local_proxy: LocalProxyConfig,
    command_tx: mpsc::UnboundedSender<TransportCommand>,
    worker: Option<thread::JoinHandle<()>>,
    watchdog_state: Arc<Mutex<String>>,
}

impl I2pTransportHandle {
    pub fn proxy_url(&self) -> Result<Url, IrohNodeError> {
        self.local_proxy.proxy_url()
    }

    pub fn local_proxy_addr(&self) -> SocketAddr {
        self.local_proxy.bind_addr()
    }

    pub fn redacted_proxy_url(&self) -> String {
        self.local_proxy.redacted_proxy_url()
    }

    pub fn heartbeat(&self) {
        let _ = self.command_tx.send(TransportCommand::Heartbeat);
    }

    pub fn watchdog_state(&self) -> String {
        self.watchdog_state
            .lock()
            .map(|state| state.clone())
            .unwrap_or_else(|_| "unknown".to_string())
    }

    pub fn stop(&mut self) {
        let _ = self.command_tx.send(TransportCommand::Stop);
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

impl Drop for I2pTransportHandle {
    fn drop(&mut self) {
        self.stop();
    }
}

pub fn start_transport(
    anonymity: &IrohAnonymityConfig,
    relay_allowlist: &[RelayUrl],
) -> Result<I2pTransportHandle, IrohNodeError> {
    if anonymity.mode != IrohAnonymityMode::I2pRelayOnly {
        return Err(IrohNodeError::I2pPolicyViolation(
            "start_transport called while anonymity mode is disabled".to_string(),
        ));
    }

    let allowlisted_targets = Arc::new(parse_allowlisted_targets(relay_allowlist)?);
    let token = ProxyAuthToken::generate();
    let (command_tx, command_rx) = mpsc::unbounded_channel::<TransportCommand>();
    let (ready_tx, ready_rx) = std_mpsc::channel::<Result<TransportReady, String>>();
    let watchdog_state = Arc::new(Mutex::new("starting".to_string()));

    let worker_watchdog_state = Arc::clone(&watchdog_state);
    let worker_allowlisted_targets = Arc::clone(&allowlisted_targets);
    let worker_token = token.clone();
    let worker_anonymity = anonymity.clone();
    let worker = thread::Builder::new()
        .name("voicesource-emissary".to_string())
        .spawn(move || {
            let runtime = match tokio::runtime::Builder::new_multi_thread()
                .enable_all()
                .worker_threads(2)
                .thread_name("voicesource-emissary-rt")
                .build()
            {
                Ok(runtime) => runtime,
                Err(error) => {
                    let count = I2P_TRANSPORT_STARTUP_FAILURES.fetch_add(1, Ordering::Relaxed) + 1;
                    warn!(
                        "i2p transport startup failed: runtime init error (count={count}): {error}"
                    );
                    let _ =
                        ready_tx.send(Err(format!("failed to create emissary runtime: {error}")));
                    return;
                }
            };

            if let Err(error) = runtime.block_on(run_transport_runtime(
                worker_anonymity,
                worker_allowlisted_targets,
                worker_token,
                command_rx,
                ready_tx,
                Arc::clone(&worker_watchdog_state),
            )) {
                let count = I2P_TRANSPORT_STARTUP_FAILURES.fetch_add(1, Ordering::Relaxed) + 1;
                warn!("i2p transport startup failed: runtime error (count={count}): {error}");
                set_watchdog_state(&worker_watchdog_state, &format!("failed:{error}"));
            }
        })
        .map_err(|error| {
            let count = I2P_TRANSPORT_STARTUP_FAILURES.fetch_add(1, Ordering::Relaxed) + 1;
            warn!("i2p transport startup failed: worker spawn error (count={count}): {error}");
            IrohNodeError::I2pUnavailable(format!("failed to spawn worker: {error}"))
        })?;

    let ready = ready_rx
        .recv_timeout(Duration::from_secs(30))
        .map_err(|_| {
            let count = I2P_TRANSPORT_STARTUP_FAILURES.fetch_add(1, Ordering::Relaxed) + 1;
            warn!("i2p transport startup failed: readiness timeout (count={count})");
            IrohNodeError::I2pUnavailable("timed out waiting for i2p transport".to_string())
        })?
        .map_err(|error| {
            let count = I2P_TRANSPORT_STARTUP_FAILURES.fetch_add(1, Ordering::Relaxed) + 1;
            warn!("i2p transport startup failed: readiness error (count={count}): {error}");
            IrohNodeError::I2pUnavailable(error)
        })?;

    let local_proxy = LocalProxyConfig::new(ready.local_proxy_addr, token);
    Ok(I2pTransportHandle {
        local_proxy,
        command_tx,
        worker: Some(worker),
        watchdog_state,
    })
}

async fn run_transport_runtime(
    anonymity: IrohAnonymityConfig,
    allowlisted_targets: Arc<BTreeSet<String>>,
    token: ProxyAuthToken,
    mut command_rx: mpsc::UnboundedReceiver<TransportCommand>,
    ready_tx: std_mpsc::Sender<Result<TransportReady, String>>,
    watchdog_state: Arc<Mutex<String>>,
) -> Result<(), IrohNodeError> {
    let emissary_config = build_emissary_config(&anonymity);
    let (mut router, _events, _router_info) =
        Router::<EmissaryRuntime>::new(emissary_config, None, None)
            .await
            .map_err(|error| {
                IrohNodeError::I2pUnavailable(format!("failed to start emissary router: {error}"))
            })?;

    let sam_tcp_port = router
        .protocol_address_info()
        .sam_tcp
        .map(|addr| addr.port())
        .ok_or_else(|| {
            IrohNodeError::I2pUnavailable("SAM TCP listener was not created".to_string())
        })?;
    let sam_udp_port = router
        .protocol_address_info()
        .sam_udp
        .map(|addr| addr.port())
        .ok_or_else(|| {
            IrohNodeError::I2pUnavailable("SAM UDP listener was not created".to_string())
        })?;

    let listener = TcpListener::bind(SocketAddr::new(IpAddr::V4(anonymity.proxy_bind_ipv4), 0))
        .await
        .map_err(|error| {
            IrohNodeError::I2pUnavailable(format!("failed to bind local proxy: {error}"))
        })?;

    ready_tx
        .send(Ok(TransportReady {
            local_proxy_addr: listener.local_addr().map_err(|error| {
                IrohNodeError::I2pUnavailable(format!(
                    "failed to query local proxy address: {error}"
                ))
            })?,
        }))
        .map_err(|error| {
            IrohNodeError::I2pUnavailable(format!("failed to report readiness: {error}"))
        })?;

    let mut session_options = SessionOptions::default();
    session_options.samv3_tcp_port = sam_tcp_port;
    session_options.samv3_udp_port = sam_udp_port;
    let local_proxy = LocalProxyConfig::new(
        listener.local_addr().map_err(|error| {
            IrohNodeError::I2pUnavailable(format!("failed to query local proxy address: {error}"))
        })?,
        token,
    );
    let expected_proxy_username = local_proxy.username().to_string();
    let expected_proxy_token = local_proxy.token().clone();
    let mut watchdog_tick = tokio::time::interval(Duration::from_secs(
        anonymity.watchdog_poll_interval_secs.max(1),
    ));
    watchdog_tick.set_missed_tick_behavior(MissedTickBehavior::Skip);
    let mut accepting = true;
    let mut last_heartbeat_unix_ms = unix_time_millis();
    set_watchdog_state(&watchdog_state, "running");

    loop {
        tokio::select! {
            command = command_rx.recv() => {
                match command {
                    Some(TransportCommand::Heartbeat) => {
                        last_heartbeat_unix_ms = unix_time_millis();
                        set_watchdog_state(&watchdog_state, "running");
                    }
                    Some(TransportCommand::Stop) | None => {
                        accepting = false;
                        set_watchdog_state(&watchdog_state, "stopping");
                        router.shutdown();
                    }
                }
            }
            _ = watchdog_tick.tick() => {
                if let Some(parent_pid) = anonymity.parent_pid {
                    if !is_pid_alive(parent_pid) {
                        accepting = false;
                        set_watchdog_state(&watchdog_state, "parent_dead");
                        let count = WATCHDOG_PARENT_DEAD_SHUTDOWNS.fetch_add(1, Ordering::Relaxed) + 1;
                        warn!("i2p watchdog shutdown: parent_dead (count={count})");
                        router.shutdown();
                    }
                }

                if let Some(timeout_secs) = anonymity.heartbeat_timeout_secs {
                    let elapsed_ms = unix_time_millis().saturating_sub(last_heartbeat_unix_ms);
                    if elapsed_ms > timeout_secs.saturating_mul(1000) {
                        accepting = false;
                        set_watchdog_state(&watchdog_state, "heartbeat_timeout");
                        let count = WATCHDOG_HEARTBEAT_TIMEOUT_SHUTDOWNS.fetch_add(1, Ordering::Relaxed) + 1;
                        warn!("i2p watchdog shutdown: heartbeat_timeout (count={count})");
                        router.shutdown();
                    }
                }
            }
            accept = listener.accept(), if accepting => {
                match accept {
                    Ok((stream, _peer_addr)) => {
                        let session_options = session_options.clone();
                        let expected_proxy_username = expected_proxy_username.clone();
                        let expected_proxy_token = expected_proxy_token.clone();
                        let allowlisted_targets = Arc::clone(&allowlisted_targets);
                        tokio::spawn(async move {
                            if let Err(error) = handle_proxy_connection(
                                stream,
                                session_options,
                                expected_proxy_username,
                                expected_proxy_token,
                                allowlisted_targets,
                            ).await {
                                debug!("local proxy connection failed: {error}");
                            }
                        });
                    }
                    Err(error) => {
                        warn!("local proxy accept error: {error}");
                    }
                }
            }
            _ = &mut router => {
                break;
            }
        }
    }

    set_watchdog_state(&watchdog_state, "stopped");
    Ok(())
}

fn build_emissary_config(anonymity: &IrohAnonymityConfig) -> EmissaryConfig {
    let mut ntcp2_key = [0u8; 32];
    let mut ntcp2_iv = [0u8; 16];
    rand::thread_rng().fill(&mut ntcp2_key);
    rand::thread_rng().fill(&mut ntcp2_iv);

    EmissaryConfig {
        allow_local: false,
        caps: None,
        refresh_interval: Some(5),
        exploratory: None,
        floodfill: false,
        i2cp_config: None,
        insecure_tunnels: false,
        metrics: None,
        net_id: None,
        ntcp2: Some(Ntcp2Config {
            port: 0,
            host: Some(anonymity.sam_bind_ipv4),
            publish: false,
            key: ntcp2_key,
            iv: ntcp2_iv,
        }),
        ssu2: None,
        profiles: Vec::new(),
        router_info: None,
        routers: Vec::new(),
        samv3_config: Some(SamConfig {
            tcp_port: anonymity.sam_tcp_port,
            udp_port: anonymity.sam_udp_port,
            host: anonymity.sam_bind_ipv4.to_string(),
        }),
        transit: None,
        signing_key: None,
        static_key: None,
    }
}

async fn handle_proxy_connection(
    mut inbound: TcpStream,
    session_options: SessionOptions,
    expected_proxy_username: String,
    expected_proxy_token: ProxyAuthToken,
    allowlisted_targets: Arc<BTreeSet<String>>,
) -> Result<(), IrohNodeError> {
    let request_bytes = read_http_request_head(&mut inbound).await?;
    let request = parse_connect_request(&request_bytes)?;
    let target_key = format!(
        "{}:{}",
        request.target_host.to_ascii_lowercase(),
        request.target_port
    );

    if !proxy_authorization_matches(
        request.proxy_authorization.as_deref(),
        &expected_proxy_username,
        expected_proxy_token.as_str(),
    ) {
        let count = PROXY_AUTH_FAILURES.fetch_add(1, Ordering::Relaxed) + 1;
        warn!("local proxy denied unauthenticated request (count={count})");
        write_http_response(
            &mut inbound,
            "407 Proxy Authentication Required",
            &[
                ("Proxy-Authenticate", "Basic realm=\"citadel-local\""),
                ("Content-Length", "0"),
            ],
        )
        .await?;
        return Err(IrohNodeError::I2pProxyAuth(
            "missing or invalid proxy credentials".to_string(),
        ));
    }

    if !allowlisted_targets.contains(&target_key) {
        let count = PROXY_ALLOWLIST_DENIALS.fetch_add(1, Ordering::Relaxed) + 1;
        warn!("local proxy rejected target `{target_key}` (count={count})");
        write_http_response(&mut inbound, "403 Forbidden", &[("Content-Length", "0")]).await?;
        return Err(IrohNodeError::I2pPolicyViolation(format!(
            "proxy target `{target_key}` is not in relay allowlist"
        )));
    }

    let mut session = Session::<style::Stream>::new(session_options)
        .await
        .map_err(|error| {
            IrohNodeError::I2pUnavailable(format!("failed to create SAM stream session: {error}"))
        })?;
    let mut outbound = session
        .connect_with_options(
            &request.target_host,
            StreamOptions {
                dst_port: request.target_port,
                src_port: 0,
            },
        )
        .await
        .map_err(|error| {
            IrohNodeError::I2pUnavailable(format!("failed to open SAM stream: {error}"))
        })?;

    write_http_response(
        &mut inbound,
        "200 Connection Established",
        &[("Content-Length", "0")],
    )
    .await?;
    let _ = copy_bidirectional(&mut inbound, &mut outbound).await;
    Ok(())
}

async fn read_http_request_head(stream: &mut TcpStream) -> Result<Vec<u8>, IrohNodeError> {
    let mut buffer = Vec::with_capacity(1024);
    let mut scratch = [0u8; 1024];
    loop {
        let read = stream.read(&mut scratch).await.map_err(|error| {
            IrohNodeError::I2pProxyAuth(format!("failed to read proxy request: {error}"))
        })?;
        if read == 0 {
            return Err(IrohNodeError::I2pProxyAuth(
                "proxy connection closed before request headers".to_string(),
            ));
        }
        buffer.extend_from_slice(&scratch[..read]);
        if buffer.windows(4).any(|window| window == b"\r\n\r\n") {
            return Ok(buffer);
        }
        if buffer.len() > MAX_HTTP_HEAD_BYTES {
            return Err(IrohNodeError::I2pProxyAuth(
                "proxy request head exceeds maximum allowed size".to_string(),
            ));
        }
    }
}

fn parse_connect_request(raw: &[u8]) -> Result<ParsedConnectRequest, IrohNodeError> {
    let mut headers = [httparse::EMPTY_HEADER; 64];
    let mut request = httparse::Request::new(&mut headers);
    let parse_status = request.parse(raw).map_err(|error| {
        IrohNodeError::I2pProxyAuth(format!("failed to parse proxy request: {error}"))
    })?;
    if !parse_status.is_complete() {
        return Err(IrohNodeError::I2pProxyAuth(
            "proxy request missing complete header block".to_string(),
        ));
    }

    if request.method != Some("CONNECT") {
        return Err(IrohNodeError::I2pProxyAuth(
            "local proxy only supports CONNECT requests".to_string(),
        ));
    }
    let authority = request
        .path
        .ok_or_else(|| IrohNodeError::I2pProxyAuth("CONNECT target is missing".to_string()))?;
    let (target_host, target_port) = parse_authority(authority)?;
    let proxy_authorization = request
        .headers
        .iter()
        .find(|header| header.name.eq_ignore_ascii_case("Proxy-Authorization"))
        .and_then(|header| std::str::from_utf8(header.value).ok())
        .map(|value| value.trim().to_string());

    Ok(ParsedConnectRequest {
        target_host,
        target_port,
        proxy_authorization,
    })
}

fn proxy_authorization_matches(
    proxy_authorization: Option<&str>,
    expected_username: &str,
    expected_token: &str,
) -> bool {
    let Some(raw_header) = proxy_authorization else {
        return false;
    };

    let Some((actual_username, actual_token)) = decode_basic_proxy_authorization(raw_header) else {
        return false;
    };
    actual_username == expected_username && actual_token == expected_token
}

fn decode_basic_proxy_authorization(value: &str) -> Option<(String, String)> {
    let trimmed = value.trim();
    let (scheme, encoded) = trimmed.split_once(' ')?;
    if !scheme.eq_ignore_ascii_case("basic") {
        return None;
    }
    let encoded = encoded.trim();
    if encoded.is_empty() {
        return None;
    }

    let decoded = URL_SAFE_NO_PAD
        .decode(encoded.as_bytes())
        .ok()
        .or_else(|| URL_SAFE.decode(encoded.as_bytes()).ok())
        .or_else(|| STANDARD_NO_PAD.decode(encoded.as_bytes()).ok())
        .or_else(|| STANDARD.decode(encoded.as_bytes()).ok())?;
    let decoded = std::str::from_utf8(&decoded).ok()?;
    let (username, token) = decoded.split_once(':')?;
    Some((username.to_string(), token.to_string()))
}

fn parse_authority(authority: &str) -> Result<(String, u16), IrohNodeError> {
    if authority.starts_with('[') {
        return Err(IrohNodeError::I2pProxyAuth(
            "ipv6 authorities are not supported by the local proxy".to_string(),
        ));
    }
    let (host, port) = authority.rsplit_once(':').ok_or_else(|| {
        IrohNodeError::I2pProxyAuth("CONNECT target must be in host:port form".to_string())
    })?;
    let host = host.trim().to_string();
    if host.is_empty() {
        return Err(IrohNodeError::I2pProxyAuth(
            "CONNECT target host cannot be empty".to_string(),
        ));
    }
    let port = port.trim().parse::<u16>().map_err(|error| {
        IrohNodeError::I2pProxyAuth(format!("invalid CONNECT target port: {error}"))
    })?;
    Ok((host, port))
}

fn parse_allowlisted_targets(
    relay_allowlist: &[RelayUrl],
) -> Result<BTreeSet<String>, IrohNodeError> {
    let mut targets = BTreeSet::new();
    for relay in relay_allowlist {
        let host = relay.host_str().ok_or_else(|| {
            IrohNodeError::I2pPolicyViolation(format!("relay URL has no host: {relay}"))
        })?;
        let port = relay.port_or_known_default().ok_or_else(|| {
            IrohNodeError::I2pPolicyViolation(format!("relay URL has no port: {relay}"))
        })?;
        targets.insert(format!("{}:{}", host.to_ascii_lowercase(), port));
    }
    if targets.is_empty() {
        return Err(IrohNodeError::I2pPolicyViolation(
            "relay allowlist cannot be empty in i2p relay-only mode".to_string(),
        ));
    }
    Ok(targets)
}

async fn write_http_response(
    stream: &mut TcpStream,
    status: &str,
    headers: &[(&str, &str)],
) -> Result<(), IrohNodeError> {
    let mut response = format!("HTTP/1.1 {status}\r\nConnection: close\r\n");
    for (name, value) in headers {
        response.push_str(name);
        response.push_str(": ");
        response.push_str(value);
        response.push_str("\r\n");
    }
    response.push_str("\r\n");
    stream
        .write_all(response.as_bytes())
        .await
        .map_err(|error| {
            IrohNodeError::I2pProxyAuth(format!("failed to write proxy response: {error}"))
        })?;
    let _ = stream.shutdown().await;
    Ok(())
}

fn set_watchdog_state(watchdog_state: &Arc<Mutex<String>>, state: &str) {
    if let Ok(mut guard) = watchdog_state.lock() {
        *guard = state.to_string();
    }
}

fn unix_time_millis() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_else(|_| Duration::from_secs(0))
        .as_millis() as u64
}

fn is_pid_alive(pid: u32) -> bool {
    #[cfg(target_os = "windows")]
    {
        let command =
            format!("tasklist /FI \"PID eq {pid}\" /FO CSV /NH | findstr /C:\",{pid},\" >NUL");
        return std::process::Command::new("cmd")
            .args(["/C", &command])
            .status()
            .map(|status| status.success())
            .unwrap_or(true);
    }

    #[cfg(not(target_os = "windows"))]
    {
        let command = format!("kill -0 {pid} >/dev/null 2>&1");
        return std::process::Command::new("sh")
            .args(["-c", &command])
            .status()
            .map(|status| status.success())
            .unwrap_or(true);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::Ipv4Addr;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    #[test]
    fn proxy_auth_token_debug_is_redacted() {
        let token = ProxyAuthToken("very-secret-token".to_string());
        assert_eq!(format!("{token:?}"), "***");
        assert_eq!(format!("{token}"), "***");
    }

    #[test]
    fn local_proxy_config_debug_redacts_token() {
        let token = ProxyAuthToken("very-secret-token".to_string());
        let config = LocalProxyConfig::new(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 17777),
            token,
        );
        let debug = format!("{config:?}");
        assert!(debug.contains("http://citadel:***@127.0.0.1:17777"));
        assert!(!debug.contains("very-secret-token"));
    }

    #[test]
    fn decode_basic_proxy_authorization_supports_urlsafe_and_standard_base64() {
        let urlsafe = format!("Basic {}", URL_SAFE_NO_PAD.encode(b"citadel:secret"));
        let standard = format!("Basic {}", STANDARD.encode(b"citadel:secret"));
        let bad = "Digest abc";

        assert_eq!(
            decode_basic_proxy_authorization(&urlsafe),
            Some(("citadel".to_string(), "secret".to_string()))
        );
        assert_eq!(
            decode_basic_proxy_authorization(&standard),
            Some(("citadel".to_string(), "secret".to_string()))
        );
        assert_eq!(decode_basic_proxy_authorization(bad), None);
    }

    #[test]
    fn parse_connect_request_requires_connect_method() {
        let request = b"GET relay.example.i2p:443 HTTP/1.1\r\nHost: relay.example.i2p:443\r\n\r\n";
        let parsed = parse_connect_request(request);
        assert!(matches!(parsed, Err(IrohNodeError::I2pProxyAuth(_))));
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn proxy_rejects_missing_credentials_with_407() {
        let response = run_proxy_exchange(
            "relay.example.i2p:443",
            None,
            Arc::new(BTreeSet::from(["relay.example.i2p:443".to_string()])),
        )
        .await;
        assert!(
            response.starts_with("HTTP/1.1 407 Proxy Authentication Required"),
            "unexpected proxy response: {response}"
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn proxy_rejects_non_allowlisted_target_with_403() {
        let valid_auth = format!("Basic {}", URL_SAFE_NO_PAD.encode(b"citadel:test-token"));
        let response = run_proxy_exchange(
            "denied.example.i2p:443",
            Some(valid_auth),
            Arc::new(BTreeSet::from(["relay.example.i2p:443".to_string()])),
        )
        .await;
        assert!(
            response.starts_with("HTTP/1.1 403 Forbidden"),
            "unexpected proxy response: {response}"
        );
    }

    async fn run_proxy_exchange(
        target: &str,
        proxy_authorization: Option<String>,
        allowlisted_targets: Arc<BTreeSet<String>>,
    ) -> String {
        let listener = TcpListener::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
            .await
            .expect("listener should bind");
        let addr = listener.local_addr().expect("listener should expose addr");

        let server = tokio::spawn(async move {
            let (stream, _) = listener
                .accept()
                .await
                .expect("server accept should succeed");
            let _ = handle_proxy_connection(
                stream,
                SessionOptions::default(),
                "citadel".to_string(),
                ProxyAuthToken("test-token".to_string()),
                allowlisted_targets,
            )
            .await;
        });

        let mut client = TcpStream::connect(addr)
            .await
            .expect("client connect should succeed");
        let mut request = format!("CONNECT {target} HTTP/1.1\r\nHost: {target}\r\n");
        if let Some(value) = proxy_authorization {
            request.push_str("Proxy-Authorization: ");
            request.push_str(&value);
            request.push_str("\r\n");
        }
        request.push_str("\r\n");
        client
            .write_all(request.as_bytes())
            .await
            .expect("request write should succeed");
        let mut response = Vec::new();
        client
            .read_to_end(&mut response)
            .await
            .expect("response read should succeed");
        server.await.expect("server task should complete");
        String::from_utf8(response).expect("response should be utf8")
    }
}
