//! Phase 7: attachment offer -> accept -> transfer primitives.

use sha2::{Digest, Sha256};
use std::path::{Component, Path};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AttachmentMediaClass {
    Image,
    Text,
    Archive,
    Binary,
    Executable,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AttachmentTransferState {
    Offered,
    Accepted,
    TransferInProgress,
    Transferred,
    Verified,
    Previewable,
    Exported,
    Rejected,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AttachmentOfferMetadata {
    pub attachment_id: String,
    pub file_name: String,
    pub size_bytes: u64,
    pub sha256_hex: String,
    pub media_class: AttachmentMediaClass,
    pub encryption_header: Vec<u8>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReceiverPolicy {
    Reject,
    QueueOnly,
    DownloadWithSizeCap { max_bytes: u64 },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TransferCheckpoint {
    pub next_chunk_index: u64,
    pub committed_bytes: u64,
    pub rolling_sha256_hex: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TransferReceipt {
    pub attachment_id: String,
    pub final_sha256_hex: String,
    pub signed_receipt: String,
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum TransferError {
    #[error("offer validation failed: {0}")]
    OfferValidation(String),
    #[error("transfer state `{from:?}` does not allow transition to `{to:?}`")]
    InvalidTransition {
        from: AttachmentTransferState,
        to: AttachmentTransferState,
    },
    #[error("receiver policy denied transfer")]
    PolicyDenied,
    #[error("chunk ordering violation: expected {expected}, got {actual}")]
    ChunkOrder { expected: u64, actual: u64 },
    #[error("chunk size exceeds remaining budget")]
    ChunkBudgetExceeded,
    #[error("integrity mismatch")]
    IntegrityMismatch,
    #[error("unsafe archive characteristics: {0}")]
    UnsafeArchive(String),
    #[error("unsafe relative path: {0}")]
    UnsafePath(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ArchiveBombPolicy {
    pub max_compression_ratio: u32,
    pub max_uncompressed_bytes: u64,
    pub max_nested_depth: u8,
}

impl Default for ArchiveBombPolicy {
    fn default() -> Self {
        Self {
            max_compression_ratio: 128,
            max_uncompressed_bytes: 256 * 1024 * 1024,
            max_nested_depth: 6,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ArchiveInspection {
    pub compressed_bytes: u64,
    pub uncompressed_bytes: u64,
    pub nested_depth: u8,
}

pub fn evaluate_archive_safety(
    inspection: ArchiveInspection,
    policy: ArchiveBombPolicy,
) -> Result<(), TransferError> {
    if inspection.compressed_bytes == 0 {
        return Err(TransferError::UnsafeArchive(
            "compressed byte count must be positive".to_string(),
        ));
    }
    if inspection.uncompressed_bytes > policy.max_uncompressed_bytes {
        return Err(TransferError::UnsafeArchive(format!(
            "uncompressed bytes {} exceed max {}",
            inspection.uncompressed_bytes, policy.max_uncompressed_bytes
        )));
    }
    if inspection.nested_depth > policy.max_nested_depth {
        return Err(TransferError::UnsafeArchive(format!(
            "nested depth {} exceeds max {}",
            inspection.nested_depth, policy.max_nested_depth
        )));
    }
    let ratio = inspection.uncompressed_bytes / inspection.compressed_bytes.max(1);
    if ratio > u64::from(policy.max_compression_ratio) {
        return Err(TransferError::UnsafeArchive(format!(
            "compression ratio {} exceeds max {}",
            ratio, policy.max_compression_ratio
        )));
    }
    Ok(())
}

pub fn sanitize_relative_attachment_path(path: &str) -> Result<String, TransferError> {
    let trimmed = path.trim();
    if trimmed.is_empty() {
        return Err(TransferError::UnsafePath("empty path".to_string()));
    }
    let candidate = Path::new(trimmed);
    if candidate.is_absolute() {
        return Err(TransferError::UnsafePath(
            "absolute path denied".to_string(),
        ));
    }

    let mut safe_segments: Vec<String> = Vec::new();
    for component in candidate.components() {
        match component {
            Component::Normal(segment) => {
                let value = segment.to_string_lossy();
                if value.contains(':') {
                    return Err(TransferError::UnsafePath(
                        "drive-qualified segment denied".to_string(),
                    ));
                }
                if value.is_empty() || value == "." || value == ".." {
                    return Err(TransferError::UnsafePath(
                        "dot-segment traversal denied".to_string(),
                    ));
                }
                safe_segments.push(value.into_owned());
            }
            Component::CurDir
            | Component::ParentDir
            | Component::RootDir
            | Component::Prefix(_) => {
                return Err(TransferError::UnsafePath(
                    "non-normal path component denied".to_string(),
                ));
            }
        }
    }
    if safe_segments.is_empty() {
        return Err(TransferError::UnsafePath(
            "no usable path segments".to_string(),
        ));
    }
    Ok(safe_segments.join("/"))
}

#[derive(Debug, Clone)]
pub struct AttachmentTransferSession {
    metadata: AttachmentOfferMetadata,
    state: AttachmentTransferState,
    policy: ReceiverPolicy,
    queued_without_download: bool,
    committed_bytes: u64,
    next_chunk_index: u64,
    rolling_hasher: Sha256,
}

impl AttachmentTransferSession {
    pub fn new(
        metadata: AttachmentOfferMetadata,
        policy: ReceiverPolicy,
    ) -> Result<Self, TransferError> {
        validate_offer_metadata(&metadata)?;
        Ok(Self {
            metadata,
            state: AttachmentTransferState::Offered,
            policy,
            queued_without_download: false,
            committed_bytes: 0,
            next_chunk_index: 0,
            rolling_hasher: Sha256::new(),
        })
    }

    pub fn state(&self) -> AttachmentTransferState {
        self.state
    }

    pub fn metadata(&self) -> &AttachmentOfferMetadata {
        &self.metadata
    }

    pub fn accept(&mut self, queue_without_download: bool) -> Result<(), TransferError> {
        if self.state != AttachmentTransferState::Offered {
            return Err(TransferError::InvalidTransition {
                from: self.state,
                to: AttachmentTransferState::Accepted,
            });
        }
        match self.policy {
            ReceiverPolicy::Reject => return Err(TransferError::PolicyDenied),
            ReceiverPolicy::QueueOnly => {
                self.queued_without_download = true;
                self.state = AttachmentTransferState::Accepted;
                return Ok(());
            }
            ReceiverPolicy::DownloadWithSizeCap { max_bytes } => {
                if self.metadata.size_bytes > max_bytes {
                    return Err(TransferError::PolicyDenied);
                }
            }
        }
        self.queued_without_download = queue_without_download;
        self.state = AttachmentTransferState::Accepted;
        Ok(())
    }

    pub fn begin_transfer(&mut self) -> Result<(), TransferError> {
        if self.state != AttachmentTransferState::Accepted {
            return Err(TransferError::InvalidTransition {
                from: self.state,
                to: AttachmentTransferState::TransferInProgress,
            });
        }
        if self.queued_without_download {
            return Err(TransferError::PolicyDenied);
        }
        self.state = AttachmentTransferState::TransferInProgress;
        Ok(())
    }

    pub fn apply_chunk(
        &mut self,
        chunk_index: u64,
        encrypted_chunk: &[u8],
    ) -> Result<TransferCheckpoint, TransferError> {
        if self.state != AttachmentTransferState::TransferInProgress {
            return Err(TransferError::InvalidTransition {
                from: self.state,
                to: AttachmentTransferState::TransferInProgress,
            });
        }
        if chunk_index != self.next_chunk_index {
            return Err(TransferError::ChunkOrder {
                expected: self.next_chunk_index,
                actual: chunk_index,
            });
        }
        let remaining = self
            .metadata
            .size_bytes
            .saturating_sub(self.committed_bytes);
        let chunk_len = u64::try_from(encrypted_chunk.len()).unwrap_or(u64::MAX);
        if chunk_len > remaining {
            return Err(TransferError::ChunkBudgetExceeded);
        }

        self.rolling_hasher.update(encrypted_chunk);
        self.committed_bytes = self.committed_bytes.saturating_add(chunk_len);
        self.next_chunk_index = self.next_chunk_index.saturating_add(1);
        if self.committed_bytes == self.metadata.size_bytes {
            self.state = AttachmentTransferState::Transferred;
        }

        Ok(TransferCheckpoint {
            next_chunk_index: self.next_chunk_index,
            committed_bytes: self.committed_bytes,
            rolling_sha256_hex: format!("{:x}", self.rolling_hasher.clone().finalize()),
        })
    }

    pub fn verify_integrity(&mut self) -> Result<TransferReceipt, TransferError> {
        if self.state != AttachmentTransferState::Transferred {
            return Err(TransferError::InvalidTransition {
                from: self.state,
                to: AttachmentTransferState::Verified,
            });
        }
        let digest = format!("{:x}", self.rolling_hasher.clone().finalize());
        if digest != self.metadata.sha256_hex {
            return Err(TransferError::IntegrityMismatch);
        }
        self.state = AttachmentTransferState::Verified;
        self.state = AttachmentTransferState::Previewable;
        Ok(TransferReceipt {
            attachment_id: self.metadata.attachment_id.clone(),
            final_sha256_hex: digest.clone(),
            signed_receipt: sign_receipt(&self.metadata.attachment_id, &digest),
        })
    }

    pub fn mark_exported(&mut self) -> Result<(), TransferError> {
        if self.state != AttachmentTransferState::Previewable {
            return Err(TransferError::InvalidTransition {
                from: self.state,
                to: AttachmentTransferState::Exported,
            });
        }
        self.state = AttachmentTransferState::Exported;
        Ok(())
    }
}

fn validate_offer_metadata(metadata: &AttachmentOfferMetadata) -> Result<(), TransferError> {
    if metadata.attachment_id.trim().is_empty() {
        return Err(TransferError::OfferValidation(
            "attachment_id must be non-empty".to_string(),
        ));
    }
    if metadata.file_name.trim().is_empty() {
        return Err(TransferError::OfferValidation(
            "file_name must be non-empty".to_string(),
        ));
    }
    if metadata.size_bytes == 0 {
        return Err(TransferError::OfferValidation(
            "size_bytes must be positive".to_string(),
        ));
    }
    if metadata.sha256_hex.len() != 64
        || !metadata.sha256_hex.chars().all(|ch| ch.is_ascii_hexdigit())
    {
        return Err(TransferError::OfferValidation(
            "sha256 must be 64 hex chars".to_string(),
        ));
    }
    Ok(())
}

fn sign_receipt(attachment_id: &str, digest: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update("voicesource-transfer-receipt-v1".as_bytes());
    hasher.update(attachment_id.as_bytes());
    hasher.update(digest.as_bytes());
    format!("{:x}", hasher.finalize())
}

#[cfg(test)]
mod tests {
    use super::{
        sanitize_relative_attachment_path, ArchiveBombPolicy, ArchiveInspection,
        AttachmentMediaClass, AttachmentOfferMetadata, AttachmentTransferSession,
        AttachmentTransferState, ReceiverPolicy,
    };
    use sha2::{Digest, Sha256};

    #[test]
    fn offer_accept_transfer_verify_happy_path() {
        let payload = b"encrypted-bytes";
        let expected_sha = format!("{:x}", Sha256::digest(payload));
        let metadata = AttachmentOfferMetadata {
            attachment_id: "att-1".to_string(),
            file_name: "document.txt".to_string(),
            size_bytes: u64::try_from(payload.len()).expect("payload length in range"),
            sha256_hex: expected_sha.clone(),
            media_class: AttachmentMediaClass::Text,
            encryption_header: vec![1, 2, 3],
        };
        let mut session = AttachmentTransferSession::new(
            metadata,
            ReceiverPolicy::DownloadWithSizeCap {
                max_bytes: 1024 * 1024,
            },
        )
        .expect("session");

        session.accept(false).expect("accept");
        session.begin_transfer().expect("begin");
        let checkpoint = session.apply_chunk(0, payload).expect("chunk");
        assert_eq!(checkpoint.committed_bytes, payload.len() as u64);
        assert_eq!(session.state(), AttachmentTransferState::Transferred);

        let receipt = session.verify_integrity().expect("verify");
        assert_eq!(receipt.final_sha256_hex, expected_sha);
        assert_eq!(session.state(), AttachmentTransferState::Previewable);
        session.mark_exported().expect("export");
        assert_eq!(session.state(), AttachmentTransferState::Exported);
    }

    #[test]
    fn queue_only_policy_never_auto_downloads() {
        let metadata = AttachmentOfferMetadata {
            attachment_id: "att-2".to_string(),
            file_name: "queued.bin".to_string(),
            size_bytes: 10,
            sha256_hex: "0".repeat(64),
            media_class: AttachmentMediaClass::Binary,
            encryption_header: vec![9],
        };
        let mut session =
            AttachmentTransferSession::new(metadata, ReceiverPolicy::QueueOnly).expect("session");
        session.accept(true).expect("accept queue");
        assert!(session.begin_transfer().is_err());
        assert_eq!(session.state(), AttachmentTransferState::Accepted);
    }

    #[test]
    fn unsafe_paths_and_archive_bombs_are_rejected() {
        assert!(sanitize_relative_attachment_path("../secrets.txt").is_err());
        assert!(sanitize_relative_attachment_path("C:/windows/system32").is_err());
        assert!(sanitize_relative_attachment_path("/etc/passwd").is_err());
        assert!(sanitize_relative_attachment_path("safe/note.txt").is_ok());

        let safe = super::evaluate_archive_safety(
            ArchiveInspection {
                compressed_bytes: 1_024,
                uncompressed_bytes: 50_000,
                nested_depth: 2,
            },
            ArchiveBombPolicy::default(),
        );
        assert!(safe.is_ok());

        let bomb = super::evaluate_archive_safety(
            ArchiveInspection {
                compressed_bytes: 32,
                uncompressed_bytes: 32 * 1024 * 1024,
                nested_depth: 12,
            },
            ArchiveBombPolicy::default(),
        );
        assert!(bomb.is_err());
    }
}
