//! Phase 1 Step 1.2: Double-ratchet-inspired state transitions and recovery hooks.

use hkdf::Hkdf;
use sha2::Sha256;
use std::collections::BTreeMap;
use std::time::{Duration, Instant};
use thiserror::Error;
use zeroize::Zeroize;

const CHAIN_KDF_CONTEXT: &[u8] = b"voicesource-ratchet-chain-v1";
const ROOT_KDF_CONTEXT: &[u8] = b"voicesource-ratchet-root-v1";
const ROTATION_KDF_CONTEXT: &[u8] = b"voicesource-ratchet-rotation-v1";
const DEFAULT_MAX_SKIP: u64 = 256;
const DEFAULT_MAX_CACHED_SKIPPED_KEYS: usize = 256;
const DEFAULT_SKIPPED_KEY_LIFETIME: Duration = Duration::from_secs(120);
const DEFAULT_ROTATION_INTERVAL_MESSAGES: u64 = 50;
const MAX_ROTATION_INTERVAL_MESSAGES: u64 = 4096;

#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum RatchetError {
    #[error("message replay detected at index {0}")]
    ReplayDetected(u64),
    #[error("skipped message key expired at index {0}")]
    ExpiredSkippedKey(u64),
    #[error("out-of-order message exceeds skip limit: requested={requested}, max_skip={max_skip}")]
    SkipLimitExceeded { requested: u64, max_skip: u64 },
    #[error("kdf output length error")]
    InvalidKdfOutput,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RatchetKeyMaterial {
    pub message_number: u64,
    pub epoch: u64,
    pub key: [u8; 32],
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RatchetResyncHint {
    pub peer_node_id: String,
    pub network_change_count: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct StoredSkippedKey {
    key: [u8; 32],
    expires_at: Instant,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RatchetState {
    root_key: [u8; 32],
    sending_chain_key: [u8; 32],
    receiving_chain_key: [u8; 32],
    send_counter: u64,
    recv_counter: u64,
    skipped_keys: BTreeMap<u64, StoredSkippedKey>,
    max_skip: u64,
    max_cached_skipped_keys: usize,
    max_skipped_key_lifetime: Duration,
    rotation_interval_messages: u64,
    rotations_applied: u64,
    recovery_epoch: u64,
    last_resync_hint: Option<RatchetResyncHint>,
}

impl RatchetState {
    pub fn new(
        root_key: [u8; 32],
        sending_chain_key: [u8; 32],
        receiving_chain_key: [u8; 32],
    ) -> Self {
        Self {
            root_key,
            sending_chain_key,
            receiving_chain_key,
            send_counter: 0,
            recv_counter: 0,
            skipped_keys: BTreeMap::new(),
            max_skip: DEFAULT_MAX_SKIP,
            max_cached_skipped_keys: DEFAULT_MAX_CACHED_SKIPPED_KEYS,
            max_skipped_key_lifetime: DEFAULT_SKIPPED_KEY_LIFETIME,
            rotation_interval_messages: DEFAULT_ROTATION_INTERVAL_MESSAGES,
            rotations_applied: 0,
            recovery_epoch: 0,
            last_resync_hint: None,
        }
    }

    pub fn with_max_skip(mut self, max_skip: u64) -> Self {
        self.max_skip = max_skip.max(1);
        self
    }

    pub fn with_max_cached_skipped_keys(mut self, max_cached_skipped_keys: usize) -> Self {
        self.max_cached_skipped_keys = max_cached_skipped_keys.max(1);
        self
    }

    pub fn with_skipped_key_lifetime(mut self, max_skipped_key_lifetime: Duration) -> Self {
        self.max_skipped_key_lifetime = max_skipped_key_lifetime;
        self
    }

    pub fn with_rotation_interval(mut self, rotation_interval_messages: u64) -> Self {
        let bounded = rotation_interval_messages
            .max(1)
            .min(MAX_ROTATION_INTERVAL_MESSAGES);
        self.rotation_interval_messages = bounded;
        self
    }

    pub fn rotation_interval(&self) -> u64 {
        self.rotation_interval_messages
    }

    pub fn rotations_applied(&self) -> u64 {
        self.rotations_applied
    }

    pub fn next_rotation_message_number(&self) -> u64 {
        let interval = self.rotation_interval_messages.max(1);
        let base = self.send_counter / interval;
        base.saturating_add(1).saturating_mul(interval)
    }

    pub fn skipped_key_count(&self) -> usize {
        self.skipped_keys.len()
    }

    pub fn max_skipped_key_lifetime(&self) -> Duration {
        self.max_skipped_key_lifetime
    }

    pub fn next_outbound_key(&mut self) -> Result<RatchetKeyMaterial, RatchetError> {
        self.maybe_rotate_before_send()?;
        let (next_chain_key, message_key) =
            derive_chain_step(&self.sending_chain_key, CHAIN_KDF_CONTEXT)?;
        self.sending_chain_key.zeroize();
        self.sending_chain_key = next_chain_key;

        let message_number = self.send_counter;
        self.send_counter += 1;

        Ok(RatchetKeyMaterial {
            message_number,
            epoch: self.recovery_epoch,
            key: message_key,
        })
    }

    pub fn receive_inbound_key(
        &mut self,
        message_number: u64,
    ) -> Result<RatchetKeyMaterial, RatchetError> {
        if message_number < self.recv_counter {
            return match self.take_skipped_key(message_number)? {
                Some(stored_key) => Ok(RatchetKeyMaterial {
                    message_number,
                    epoch: self.recovery_epoch,
                    key: stored_key,
                }),
                None => Err(RatchetError::ReplayDetected(message_number)),
            };
        }

        self.prune_expired_skipped_keys();
        let distance = message_number.saturating_sub(self.recv_counter);
        if distance > self.max_skip {
            return Err(RatchetError::SkipLimitExceeded {
                requested: distance,
                max_skip: self.max_skip,
            });
        }

        while self.recv_counter < message_number {
            let (next_chain_key, skipped_message_key) =
                derive_chain_step(&self.receiving_chain_key, CHAIN_KDF_CONTEXT)?;
            self.receiving_chain_key.zeroize();
            self.receiving_chain_key = next_chain_key;
            self.insert_skipped_key(self.recv_counter, skipped_message_key);
            self.recv_counter += 1;
        }

        let (next_chain_key, message_key) =
            derive_chain_step(&self.receiving_chain_key, CHAIN_KDF_CONTEXT)?;
        self.receiving_chain_key.zeroize();
        self.receiving_chain_key = next_chain_key;
        self.recv_counter += 1;

        Ok(RatchetKeyMaterial {
            message_number,
            epoch: self.recovery_epoch,
            key: message_key,
        })
    }

    pub fn recover_after_compromise(
        &mut self,
        new_shared_secret: [u8; 32],
    ) -> Result<(), RatchetError> {
        let (next_root, next_send_chain, next_receive_chain) =
            derive_root_step(&self.root_key, &new_shared_secret)?;

        self.root_key.zeroize();
        self.sending_chain_key.zeroize();
        self.receiving_chain_key.zeroize();
        self.root_key = next_root;
        self.sending_chain_key = next_send_chain;
        self.receiving_chain_key = next_receive_chain;
        self.send_counter = 0;
        self.recv_counter = 0;
        self.rotations_applied = 0;
        self.clear_skipped_keys();
        self.recovery_epoch += 1;
        Ok(())
    }

    pub fn record_network_change_resync(
        &mut self,
        peer_node_id: impl Into<String>,
        network_change_count: u64,
    ) -> RatchetResyncHint {
        let hint = RatchetResyncHint {
            peer_node_id: peer_node_id.into(),
            network_change_count,
        };
        self.last_resync_hint = Some(hint.clone());
        hint
    }

    pub fn last_resync_hint(&self) -> Option<&RatchetResyncHint> {
        self.last_resync_hint.as_ref()
    }

    pub fn recovery_epoch(&self) -> u64 {
        self.recovery_epoch
    }

    pub fn prune_expired_skipped_keys(&mut self) -> usize {
        let now = Instant::now();
        let expired = self
            .skipped_keys
            .iter()
            .filter_map(|(message_number, stored)| {
                (stored.expires_at <= now).then_some(*message_number)
            })
            .collect::<Vec<_>>();

        let mut removed = 0usize;
        for message_number in expired {
            if let Some(mut stored) = self.skipped_keys.remove(&message_number) {
                stored.key.zeroize();
                removed += 1;
            }
        }
        removed
    }

    fn insert_skipped_key(&mut self, message_number: u64, key: [u8; 32]) {
        self.prune_expired_skipped_keys();
        while self.skipped_keys.len() >= self.max_cached_skipped_keys {
            if let Some((&oldest_message_number, _)) = self.skipped_keys.iter().next() {
                if let Some(mut evicted) = self.skipped_keys.remove(&oldest_message_number) {
                    evicted.key.zeroize();
                }
            } else {
                break;
            }
        }

        let expires_at = Instant::now() + self.max_skipped_key_lifetime;
        self.skipped_keys
            .insert(message_number, StoredSkippedKey { key, expires_at });
    }

    fn take_skipped_key(&mut self, message_number: u64) -> Result<Option<[u8; 32]>, RatchetError> {
        let Some(mut stored) = self.skipped_keys.remove(&message_number) else {
            return Ok(None);
        };

        if stored.expires_at <= Instant::now() {
            stored.key.zeroize();
            return Err(RatchetError::ExpiredSkippedKey(message_number));
        }

        let key = stored.key;
        stored.key.zeroize();
        Ok(Some(key))
    }

    fn clear_skipped_keys(&mut self) {
        for stored in self.skipped_keys.values_mut() {
            stored.key.zeroize();
        }
        self.skipped_keys.clear();
    }

    fn maybe_rotate_before_send(&mut self) -> Result<(), RatchetError> {
        if self.send_counter == 0 {
            return Ok(());
        }
        if self.send_counter % self.rotation_interval_messages != 0 {
            return Ok(());
        }

        let rotation_secret =
            derive_rotation_secret(&self.root_key, self.send_counter, self.recovery_epoch)?;
        let (next_root, next_send_chain, next_receive_chain) =
            derive_root_step(&self.root_key, &rotation_secret)?;

        self.root_key.zeroize();
        self.sending_chain_key.zeroize();
        self.receiving_chain_key.zeroize();
        self.root_key = next_root;
        self.sending_chain_key = next_send_chain;
        self.receiving_chain_key = next_receive_chain;
        self.clear_skipped_keys();
        self.rotations_applied = self.rotations_applied.saturating_add(1);
        self.recovery_epoch = self.recovery_epoch.saturating_add(1);
        Ok(())
    }
}

impl Drop for RatchetState {
    fn drop(&mut self) {
        self.root_key.zeroize();
        self.sending_chain_key.zeroize();
        self.receiving_chain_key.zeroize();
        self.clear_skipped_keys();
    }
}

fn derive_chain_step(
    chain_key: &[u8; 32],
    context: &[u8],
) -> Result<([u8; 32], [u8; 32]), RatchetError> {
    let hkdf = Hkdf::<Sha256>::new(Some(chain_key), context);
    let mut out = [0u8; 64];
    hkdf.expand(b"chain-step", &mut out)
        .map_err(|_| RatchetError::InvalidKdfOutput)?;

    let mut next_chain_key = [0u8; 32];
    next_chain_key.copy_from_slice(&out[0..32]);

    let mut message_key = [0u8; 32];
    message_key.copy_from_slice(&out[32..64]);
    Ok((next_chain_key, message_key))
}

fn derive_root_step(
    current_root: &[u8; 32],
    shared_secret: &[u8; 32],
) -> Result<([u8; 32], [u8; 32], [u8; 32]), RatchetError> {
    let hkdf = Hkdf::<Sha256>::new(Some(current_root), shared_secret);
    let mut out = [0u8; 96];
    hkdf.expand(ROOT_KDF_CONTEXT, &mut out)
        .map_err(|_| RatchetError::InvalidKdfOutput)?;

    let mut next_root = [0u8; 32];
    next_root.copy_from_slice(&out[0..32]);

    let mut next_send_chain = [0u8; 32];
    next_send_chain.copy_from_slice(&out[32..64]);

    let mut next_receive_chain = [0u8; 32];
    next_receive_chain.copy_from_slice(&out[64..96]);

    Ok((next_root, next_send_chain, next_receive_chain))
}

fn derive_rotation_secret(
    current_root: &[u8; 32],
    send_counter: u64,
    epoch: u64,
) -> Result<[u8; 32], RatchetError> {
    let hkdf = Hkdf::<Sha256>::new(Some(current_root), ROTATION_KDF_CONTEXT);
    let mut out = [0u8; 32];
    let mut info = [0u8; 16];
    info[0..8].copy_from_slice(&send_counter.to_le_bytes());
    info[8..16].copy_from_slice(&epoch.to_le_bytes());
    hkdf.expand(&info, &mut out)
        .map_err(|_| RatchetError::InvalidKdfOutput)?;
    Ok(out)
}
