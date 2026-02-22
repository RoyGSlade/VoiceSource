//! Phase 7: safe preview transforms for quarantine-first attachment handling.

use crate::transfer::AttachmentMediaClass;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PreviewKind {
    ImageMetadata,
    TextSnippet,
    ZipManifest,
    MetadataOnly,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PreviewPolicy {
    pub max_text_bytes: usize,
    pub max_zip_entries: usize,
    pub max_image_bytes: usize,
}

impl Default for PreviewPolicy {
    fn default() -> Self {
        Self {
            max_text_bytes: 4 * 1024,
            max_zip_entries: 128,
            max_image_bytes: 8 * 1024 * 1024,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PreviewContent {
    ImageMetadata {
        width: u32,
        height: u32,
        format: String,
    },
    TextSnippet {
        text: String,
        truncated: bool,
    },
    ZipManifest {
        entries: Vec<String>,
        truncated: bool,
    },
    MetadataOnly {
        reason: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SafePreview {
    pub kind: PreviewKind,
    pub memory_only: bool,
    pub content: PreviewContent,
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum PreviewError {
    #[error("preview denied: {0}")]
    Denied(String),
    #[error("preview decode error: {0}")]
    Decode(String),
}

pub fn safe_preview_from_bytes(
    file_name: &str,
    media_class: AttachmentMediaClass,
    encrypted_payload: &[u8],
    policy: PreviewPolicy,
) -> Result<SafePreview, PreviewError> {
    if encrypted_payload.is_empty() {
        return Err(PreviewError::Denied("empty payload".to_string()));
    }

    if is_executable(file_name, media_class) {
        return Ok(SafePreview {
            kind: PreviewKind::MetadataOnly,
            memory_only: true,
            content: PreviewContent::MetadataOnly {
                reason: "executables are metadata-only in preview path".to_string(),
            },
        });
    }

    match media_class {
        AttachmentMediaClass::Image => preview_image(encrypted_payload, policy),
        AttachmentMediaClass::Text => preview_text(encrypted_payload, policy),
        AttachmentMediaClass::Archive => preview_zip_manifest(encrypted_payload, policy),
        AttachmentMediaClass::Binary | AttachmentMediaClass::Executable => Ok(SafePreview {
            kind: PreviewKind::MetadataOnly,
            memory_only: true,
            content: PreviewContent::MetadataOnly {
                reason: "binary payload preview disabled".to_string(),
            },
        }),
    }
}

fn preview_image(payload: &[u8], policy: PreviewPolicy) -> Result<SafePreview, PreviewError> {
    if payload.len() > policy.max_image_bytes {
        return Err(PreviewError::Denied(
            "image exceeds preview byte budget".to_string(),
        ));
    }
    if payload.starts_with(b"\x89PNG\r\n\x1a\n") && payload.len() >= 24 {
        let width = u32::from_be_bytes([payload[16], payload[17], payload[18], payload[19]]);
        let height = u32::from_be_bytes([payload[20], payload[21], payload[22], payload[23]]);
        return Ok(SafePreview {
            kind: PreviewKind::ImageMetadata,
            memory_only: true,
            content: PreviewContent::ImageMetadata {
                width,
                height,
                format: "png".to_string(),
            },
        });
    }
    if payload.starts_with(&[0xFF, 0xD8, 0xFF]) {
        return Ok(SafePreview {
            kind: PreviewKind::ImageMetadata,
            memory_only: true,
            content: PreviewContent::ImageMetadata {
                width: 0,
                height: 0,
                format: "jpeg".to_string(),
            },
        });
    }
    Err(PreviewError::Decode(
        "unsupported image format for safe metadata decode".to_string(),
    ))
}

fn preview_text(payload: &[u8], policy: PreviewPolicy) -> Result<SafePreview, PreviewError> {
    let truncated = payload.len() > policy.max_text_bytes;
    let slice = if truncated {
        &payload[..policy.max_text_bytes]
    } else {
        payload
    };
    let text = String::from_utf8_lossy(slice).to_string();
    Ok(SafePreview {
        kind: PreviewKind::TextSnippet,
        memory_only: true,
        content: PreviewContent::TextSnippet { text, truncated },
    })
}

fn preview_zip_manifest(
    payload: &[u8],
    policy: PreviewPolicy,
) -> Result<SafePreview, PreviewError> {
    if !payload.starts_with(b"PK\x03\x04") {
        return Err(PreviewError::Decode(
            "archive preview supports zip signatures only".to_string(),
        ));
    }
    let mut entries = Vec::new();
    let mut idx = 0usize;
    while idx + 30 <= payload.len() && entries.len() < policy.max_zip_entries {
        if &payload[idx..idx + 4] != b"PK\x03\x04" {
            break;
        }
        let name_len = u16::from_le_bytes([payload[idx + 26], payload[idx + 27]]) as usize;
        let extra_len = u16::from_le_bytes([payload[idx + 28], payload[idx + 29]]) as usize;
        let name_start = idx + 30;
        let name_end = name_start.saturating_add(name_len);
        if name_end > payload.len() {
            break;
        }
        let name = String::from_utf8_lossy(&payload[name_start..name_end]).to_string();
        entries.push(name);
        idx = name_end.saturating_add(extra_len);
    }

    if entries.is_empty() {
        return Err(PreviewError::Decode(
            "zip manifest parsing found no entries".to_string(),
        ));
    }

    let truncated = entries.len() >= policy.max_zip_entries;
    Ok(SafePreview {
        kind: PreviewKind::ZipManifest,
        memory_only: true,
        content: PreviewContent::ZipManifest { entries, truncated },
    })
}

fn is_executable(file_name: &str, media_class: AttachmentMediaClass) -> bool {
    if media_class == AttachmentMediaClass::Executable {
        return true;
    }
    let lower = file_name.to_ascii_lowercase();
    [".exe", ".dll", ".bat", ".cmd", ".sh", ".ps1", ".js", ".msi"]
        .iter()
        .any(|suffix| lower.ends_with(suffix))
}

#[cfg(test)]
mod tests {
    use super::{safe_preview_from_bytes, PreviewContent, PreviewKind, PreviewPolicy};
    use crate::transfer::AttachmentMediaClass;

    #[test]
    fn executable_preview_is_metadata_only() {
        let preview = safe_preview_from_bytes(
            "setup.exe",
            AttachmentMediaClass::Executable,
            b"MZ......",
            PreviewPolicy::default(),
        )
        .expect("preview");
        assert_eq!(preview.kind, PreviewKind::MetadataOnly);
        assert!(preview.memory_only);
    }

    #[test]
    fn text_preview_is_clamped_and_memory_only() {
        let payload = vec![b'a'; 6 * 1024];
        let preview = safe_preview_from_bytes(
            "notes.txt",
            AttachmentMediaClass::Text,
            &payload,
            PreviewPolicy::default(),
        )
        .expect("preview");
        assert_eq!(preview.kind, PreviewKind::TextSnippet);
        assert!(preview.memory_only);
        match preview.content {
            PreviewContent::TextSnippet { truncated, .. } => assert!(truncated),
            other => panic!("unexpected content: {other:?}"),
        }
    }
}
