//! Phase 1 Step 1.3: traffic camouflage and deterministic chaff cadence.

use crate::audio_codec::NORMALIZED_PAYLOAD_BYTES;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ChaffProfile {
    pub enabled: bool,
    pub cadence_frames: u64,
    pub normalized_payload_bytes: usize,
}

impl Default for ChaffProfile {
    fn default() -> Self {
        Self {
            enabled: true,
            cadence_frames: 3,
            normalized_payload_bytes: NORMALIZED_PAYLOAD_BYTES,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChaffScheduler {
    profile: ChaffProfile,
    next_due_tick: u64,
}

impl ChaffScheduler {
    pub fn new(profile: ChaffProfile) -> Self {
        Self {
            profile,
            next_due_tick: 0,
        }
    }

    pub fn profile(&self) -> ChaffProfile {
        self.profile
    }

    pub fn set_profile(&mut self, profile: ChaffProfile) {
        self.profile = profile;
        self.next_due_tick = 0;
    }

    pub fn should_emit(&mut self, tick: u64) -> bool {
        if !self.profile.enabled {
            return false;
        }

        if tick >= self.next_due_tick {
            self.next_due_tick = tick.saturating_add(self.profile.cadence_frames.max(1));
            return true;
        }
        false
    }
}
