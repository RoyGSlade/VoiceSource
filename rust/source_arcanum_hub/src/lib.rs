//! Phase 7: local hub lease and capability orchestration.

use std::collections::{HashMap, VecDeque};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HubLeaseRequest {
    pub session_id: String,
    pub capability_token: String,
    pub model_id: String,
    pub ttl_seconds: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HubLeaseGrant {
    pub lease_id: String,
    pub session_id: String,
    pub model_id: String,
    pub expires_at_unix_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HubLeaseError {
    Unauthorized,
    InvalidRequest(String),
    ModelBusy(String),
    UnknownLease(String),
    RateLimited { retry_after_ms: u64 },
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct LeaseEntry {
    lease_id: String,
    session_id: String,
    model_id: String,
    expires_at_unix_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HubLeaseManager {
    max_ttl_seconds: u32,
    max_requests_per_window: usize,
    rate_window_ms: u64,
    next_lease_counter: u64,
    session_capabilities: HashMap<String, String>,
    active_leases: HashMap<String, LeaseEntry>,
    model_to_lease: HashMap<String, String>,
    session_rate: HashMap<String, VecDeque<u64>>,
}

impl Default for HubLeaseManager {
    fn default() -> Self {
        Self::new(300, 12, 1_000)
    }
}

impl HubLeaseManager {
    pub fn new(max_ttl_seconds: u32, max_requests_per_window: usize, rate_window_ms: u64) -> Self {
        Self {
            max_ttl_seconds: max_ttl_seconds.max(5),
            max_requests_per_window: max_requests_per_window.max(1),
            rate_window_ms: rate_window_ms.max(100),
            next_lease_counter: 0,
            session_capabilities: HashMap::new(),
            active_leases: HashMap::new(),
            model_to_lease: HashMap::new(),
            session_rate: HashMap::new(),
        }
    }

    pub fn issue_capability(&mut self, session_id: &str, scope: &str) -> String {
        let token = format!("hub::{session_id}::{scope}::{}", self.next_lease_counter);
        self.next_lease_counter = self.next_lease_counter.saturating_add(1);
        self.session_capabilities
            .insert(token.clone(), session_id.to_string());
        token
    }

    pub fn request_lease(
        &mut self,
        request: HubLeaseRequest,
    ) -> Result<HubLeaseGrant, HubLeaseError> {
        if request.session_id.trim().is_empty() || request.model_id.trim().is_empty() {
            return Err(HubLeaseError::InvalidRequest(
                "session_id and model_id must be non-empty".to_string(),
            ));
        }
        if request.ttl_seconds == 0 {
            return Err(HubLeaseError::InvalidRequest(
                "ttl_seconds must be positive".to_string(),
            ));
        }
        if !self.validate_capability(&request.capability_token, &request.session_id) {
            return Err(HubLeaseError::Unauthorized);
        }
        let now = unix_ms_now();
        self.prune_expired(now);
        self.enforce_rate_limit(&request.session_id, now)?;

        if let Some(existing_lease_id) = self.model_to_lease.get(&request.model_id) {
            if let Some(existing) = self.active_leases.get(existing_lease_id) {
                if existing.session_id != request.session_id {
                    return Err(HubLeaseError::ModelBusy(request.model_id.clone()));
                }
            }
        }

        let ttl = request.ttl_seconds.min(self.max_ttl_seconds);
        let expires_at = now.saturating_add(u64::from(ttl) * 1000);
        let lease_id = format!("lease-{}", self.next_lease_counter);
        self.next_lease_counter = self.next_lease_counter.saturating_add(1);

        let entry = LeaseEntry {
            lease_id: lease_id.clone(),
            session_id: request.session_id.clone(),
            model_id: request.model_id.clone(),
            expires_at_unix_ms: expires_at,
        };
        self.model_to_lease
            .insert(entry.model_id.clone(), entry.lease_id.clone());
        self.active_leases
            .insert(entry.lease_id.clone(), entry.clone());

        Ok(HubLeaseGrant {
            lease_id,
            session_id: request.session_id,
            model_id: request.model_id,
            expires_at_unix_ms: expires_at,
        })
    }

    pub fn renew_lease(
        &mut self,
        lease_id: &str,
        capability_token: &str,
        ttl_seconds: u32,
    ) -> Result<HubLeaseGrant, HubLeaseError> {
        let now = unix_ms_now();
        self.prune_expired(now);
        let session_id = self
            .active_leases
            .get(lease_id)
            .map(|entry| entry.session_id.clone())
            .ok_or_else(|| HubLeaseError::UnknownLease(lease_id.to_string()))?;
        if !self.validate_capability(capability_token, &session_id) {
            return Err(HubLeaseError::Unauthorized);
        }
        let existing = self
            .active_leases
            .get_mut(lease_id)
            .ok_or_else(|| HubLeaseError::UnknownLease(lease_id.to_string()))?;

        let ttl = ttl_seconds.max(1).min(self.max_ttl_seconds);
        existing.expires_at_unix_ms = now.saturating_add(u64::from(ttl) * 1000);
        Ok(HubLeaseGrant {
            lease_id: existing.lease_id.clone(),
            session_id: existing.session_id.clone(),
            model_id: existing.model_id.clone(),
            expires_at_unix_ms: existing.expires_at_unix_ms,
        })
    }

    pub fn release_lease(
        &mut self,
        lease_id: &str,
        capability_token: &str,
    ) -> Result<(), HubLeaseError> {
        let existing = self
            .active_leases
            .get(lease_id)
            .ok_or_else(|| HubLeaseError::UnknownLease(lease_id.to_string()))?
            .clone();
        if !self.validate_capability(capability_token, &existing.session_id) {
            return Err(HubLeaseError::Unauthorized);
        }
        self.active_leases.remove(lease_id);
        self.model_to_lease.remove(&existing.model_id);
        Ok(())
    }

    pub fn active_lease_count(&self) -> usize {
        self.active_leases.len()
    }

    pub fn has_active_lease(&self, model_id: &str) -> bool {
        self.model_to_lease.contains_key(model_id)
    }

    fn enforce_rate_limit(&mut self, session_id: &str, now: u64) -> Result<(), HubLeaseError> {
        let history = self
            .session_rate
            .entry(session_id.to_string())
            .or_insert_with(VecDeque::new);
        while let Some(&oldest) = history.front() {
            if now.saturating_sub(oldest) > self.rate_window_ms {
                history.pop_front();
            } else {
                break;
            }
        }
        if history.len() >= self.max_requests_per_window {
            let oldest = history.front().copied().unwrap_or(now);
            let retry_after_ms = self
                .rate_window_ms
                .saturating_sub(now.saturating_sub(oldest))
                .max(1);
            return Err(HubLeaseError::RateLimited { retry_after_ms });
        }
        history.push_back(now);
        Ok(())
    }

    fn prune_expired(&mut self, now: u64) {
        let expired_ids = self
            .active_leases
            .values()
            .filter(|entry| entry.expires_at_unix_ms <= now)
            .map(|entry| entry.lease_id.clone())
            .collect::<Vec<_>>();
        for lease_id in expired_ids {
            if let Some(entry) = self.active_leases.remove(&lease_id) {
                self.model_to_lease.remove(&entry.model_id);
            }
        }
    }

    fn validate_capability(&self, token: &str, session_id: &str) -> bool {
        self.session_capabilities
            .get(token)
            .map(|owner| owner == session_id)
            .unwrap_or(false)
    }
}

fn unix_ms_now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or(Duration::from_secs(0))
        .as_millis()
        .try_into()
        .unwrap_or(u64::MAX)
}

#[cfg(test)]
mod tests {
    use super::{HubLeaseError, HubLeaseManager, HubLeaseRequest};

    #[test]
    fn lease_requires_valid_capability_and_enforces_exclusivity() {
        let mut manager = HubLeaseManager::new(60, 8, 1_000);
        let token_a = manager.issue_capability("session-a", "hub:lease");
        let token_b = manager.issue_capability("session-b", "hub:lease");

        let lease_a = manager
            .request_lease(HubLeaseRequest {
                session_id: "session-a".to_string(),
                capability_token: token_a.clone(),
                model_id: "stt-base".to_string(),
                ttl_seconds: 20,
            })
            .expect("lease_a");
        assert!(manager.has_active_lease("stt-base"));

        let denied = manager.request_lease(HubLeaseRequest {
            session_id: "session-b".to_string(),
            capability_token: token_b.clone(),
            model_id: "stt-base".to_string(),
            ttl_seconds: 20,
        });
        assert!(matches!(denied, Err(HubLeaseError::ModelBusy(_))));

        manager
            .release_lease(&lease_a.lease_id, &token_a)
            .expect("release");
        assert!(!manager.has_active_lease("stt-base"));
    }

    #[test]
    fn unauthorized_capability_is_denied() {
        let mut manager = HubLeaseManager::default();
        let denied = manager.request_lease(HubLeaseRequest {
            session_id: "session-a".to_string(),
            capability_token: "invalid".to_string(),
            model_id: "tts-small".to_string(),
            ttl_seconds: 10,
        });
        assert_eq!(denied, Err(HubLeaseError::Unauthorized));
    }

    #[test]
    fn request_burst_is_rate_limited() {
        let mut manager = HubLeaseManager::new(60, 2, 60_000);
        let token = manager.issue_capability("session-a", "hub:lease");

        for idx in 0..2 {
            let model_id = format!("model-{idx}");
            let lease = manager.request_lease(HubLeaseRequest {
                session_id: "session-a".to_string(),
                capability_token: token.clone(),
                model_id,
                ttl_seconds: 10,
            });
            assert!(lease.is_ok());
        }

        let denied = manager.request_lease(HubLeaseRequest {
            session_id: "session-a".to_string(),
            capability_token: token,
            model_id: "model-3".to_string(),
            ttl_seconds: 10,
        });
        assert!(matches!(denied, Err(HubLeaseError::RateLimited { .. })));
    }
}
