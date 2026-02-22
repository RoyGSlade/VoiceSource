//! Phase 1 Step 1.2: Ed25519 identity, fingerprinting, and trust assertions.

use ed25519_dalek::{Signature, Signer, SigningKey, Verifier, VerifyingKey};
use rand::rngs::OsRng;
use sha2::{Digest, Sha256};
use thiserror::Error;
use zeroize::Zeroize;

const NODE_BINDING_DOMAIN: &[u8] = b"voicesource-node-binding-v1";

#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum IdentityError {
    #[error("invalid public key bytes")]
    InvalidPublicKey,
    #[error("signature verification failed")]
    SignatureVerificationFailed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FingerprintVerificationMethod {
    ManualCompare,
    VoiceReadback,
    QrScan,
    SafetyNumber,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FingerprintVerificationStatus {
    Pending,
    Verified {
        method: FingerprintVerificationMethod,
        observed_fingerprint: String,
    },
    Mismatch {
        method: FingerprintVerificationMethod,
        observed_fingerprint: String,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IdentityTrustState {
    Trusted,
    Unverified,
    Blocked,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct IdentityPublicKey {
    bytes: [u8; 32],
}

impl IdentityPublicKey {
    pub fn from_bytes(bytes: [u8; 32]) -> Self {
        Self { bytes }
    }

    pub fn as_bytes(&self) -> [u8; 32] {
        self.bytes
    }

    pub fn to_hex(&self) -> String {
        hex::encode(self.bytes)
    }

    pub fn fingerprint(&self) -> String {
        fingerprint_for_public_key(&self.bytes)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IdentityTrustAssertion {
    pub peer_node_id: String,
    pub peer_public_key: IdentityPublicKey,
    pub expected_key_fingerprint: String,
    pub expected_node_bound_fingerprint: String,
    pub verification: FingerprintVerificationStatus,
    pub relay_policy_violated: bool,
}

impl IdentityTrustAssertion {
    pub fn new(peer_node_id: impl Into<String>, peer_public_key: IdentityPublicKey) -> Self {
        let peer_node_id = peer_node_id.into();
        let expected_key_fingerprint = peer_public_key.fingerprint();
        let expected_node_bound_fingerprint =
            node_bound_fingerprint(&peer_node_id, &peer_public_key.bytes);
        Self {
            peer_node_id,
            peer_public_key,
            expected_key_fingerprint,
            expected_node_bound_fingerprint,
            verification: FingerprintVerificationStatus::Pending,
            relay_policy_violated: false,
        }
    }

    pub fn verify_out_of_band(
        &mut self,
        observed_fingerprint: &str,
        method: FingerprintVerificationMethod,
    ) {
        if observed_fingerprint == self.expected_node_bound_fingerprint {
            self.verification = FingerprintVerificationStatus::Verified {
                method,
                observed_fingerprint: observed_fingerprint.to_string(),
            };
        } else {
            self.verification = FingerprintVerificationStatus::Mismatch {
                method,
                observed_fingerprint: observed_fingerprint.to_string(),
            };
        }
    }

    pub fn mark_relay_policy_violation(&mut self) {
        self.relay_policy_violated = true;
    }

    pub fn trust_state(&self) -> IdentityTrustState {
        if self.relay_policy_violated {
            return IdentityTrustState::Blocked;
        }

        match self.verification {
            FingerprintVerificationStatus::Pending => IdentityTrustState::Unverified,
            FingerprintVerificationStatus::Verified { .. } => IdentityTrustState::Trusted,
            FingerprintVerificationStatus::Mismatch { .. } => IdentityTrustState::Blocked,
        }
    }
}

pub struct IdentityKeyPair {
    seed: [u8; 32],
    public_key: IdentityPublicKey,
}

impl IdentityKeyPair {
    pub fn generate() -> Self {
        let mut rng = OsRng;
        let signing_key = SigningKey::generate(&mut rng);
        Self {
            seed: signing_key.to_bytes(),
            public_key: IdentityPublicKey::from_bytes(signing_key.verifying_key().to_bytes()),
        }
    }

    pub fn from_seed(seed: [u8; 32]) -> Self {
        let signing_key = SigningKey::from_bytes(&seed);
        Self {
            seed,
            public_key: IdentityPublicKey::from_bytes(signing_key.verifying_key().to_bytes()),
        }
    }

    pub fn public_key(&self) -> IdentityPublicKey {
        self.public_key
    }

    pub fn public_key_bytes(&self) -> [u8; 32] {
        self.public_key().as_bytes()
    }

    pub fn public_key_hex(&self) -> String {
        self.public_key().to_hex()
    }

    pub fn sign(&self, message: &[u8]) -> [u8; 64] {
        let signing_key = SigningKey::from_bytes(&self.seed);
        signing_key.sign(message).to_bytes()
    }

    pub fn build_trust_assertion(&self, peer_node_id: impl Into<String>) -> IdentityTrustAssertion {
        IdentityTrustAssertion::new(peer_node_id, self.public_key())
    }

    pub fn verify_signature(
        public_key: IdentityPublicKey,
        message: &[u8],
        signature_bytes: [u8; 64],
    ) -> Result<(), IdentityError> {
        let verifying_key = VerifyingKey::from_bytes(&public_key.bytes)
            .map_err(|_| IdentityError::InvalidPublicKey)?;
        let signature = Signature::from_bytes(&signature_bytes);
        verifying_key
            .verify(message, &signature)
            .map_err(|_| IdentityError::SignatureVerificationFailed)
    }

    pub fn verify_signature_bytes(
        public_key_bytes: [u8; 32],
        message: &[u8],
        signature_bytes: [u8; 64],
    ) -> Result<(), IdentityError> {
        Self::verify_signature(
            IdentityPublicKey::from_bytes(public_key_bytes),
            message,
            signature_bytes,
        )
    }

    /// Explicitly clears long-lived identity secret material.
    pub fn zeroize_key_material(&mut self) {
        self.seed.zeroize();
    }
}

impl Drop for IdentityKeyPair {
    fn drop(&mut self) {
        self.zeroize_key_material();
    }
}

fn fingerprint_for_public_key(public_key: &[u8; 32]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(public_key);
    hex::encode(hasher.finalize())
}

fn node_bound_fingerprint(peer_node_id: &str, public_key: &[u8; 32]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(NODE_BINDING_DOMAIN);
    hasher.update(peer_node_id.as_bytes());
    hasher.update(public_key);
    hex::encode(hasher.finalize())
}
