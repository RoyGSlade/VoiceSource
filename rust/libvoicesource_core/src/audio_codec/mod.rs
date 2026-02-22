//! Phase 1 Step 1.3: frame normalization, jitter buffering, and latency summaries.

use std::collections::BTreeMap;

pub const FRAME_DURATION_MS: u64 = 20;
pub const OPUS_FRAME_SAMPLES_48K_20MS: usize = 960;
pub const NORMALIZED_PAYLOAD_BYTES: usize = 256;
pub const OPUS_SUPPORTED_SAMPLE_RATES: [u32; 5] = [8_000, 12_000, 16_000, 24_000, 48_000];

pub fn is_supported_opus_sample_rate(sample_rate: u32) -> bool {
    OPUS_SUPPORTED_SAMPLE_RATES.contains(&sample_rate)
}

pub fn frame_samples_for_duration(sample_rate: u32, frame_duration_ms: u64) -> Option<usize> {
    let samples = sample_rate as u64 * frame_duration_ms;
    if samples % 1_000 != 0 {
        return None;
    }
    usize::try_from(samples / 1_000).ok()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FrameKind {
    Voice,
    Chaff,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EncodedFrame {
    pub sequence: u64,
    pub capture_tick: u64,
    pub kind: FrameKind,
    pub normalized_payload_bytes: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct JitterBufferConfig {
    pub target_depth_frames: usize,
    pub max_frames: usize,
}

impl Default for JitterBufferConfig {
    fn default() -> Self {
        Self {
            target_depth_frames: 2,
            max_frames: 64,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JitterBuffer {
    config: JitterBufferConfig,
    queue: BTreeMap<u64, EncodedFrame>,
    next_expected_sequence: u64,
    dropped_frames: u64,
}

impl JitterBuffer {
    pub fn new(config: JitterBufferConfig) -> Self {
        Self {
            config,
            queue: BTreeMap::new(),
            next_expected_sequence: 0,
            dropped_frames: 0,
        }
    }

    pub fn reset(&mut self) {
        self.queue.clear();
        self.next_expected_sequence = 0;
        self.dropped_frames = 0;
    }

    pub fn push(&mut self, frame: EncodedFrame) {
        self.queue.insert(frame.sequence, frame);
        while self.queue.len() > self.config.max_frames {
            if let Some((&oldest_seq, _)) = self.queue.iter().next() {
                self.queue.remove(&oldest_seq);
                self.dropped_frames += 1;
            } else {
                break;
            }
        }
    }

    pub fn pop_for_playout(&mut self) -> Option<EncodedFrame> {
        if self.queue.len() < self.config.target_depth_frames {
            return None;
        }

        if let Some(frame) = self.queue.remove(&self.next_expected_sequence) {
            self.next_expected_sequence += 1;
            return Some(frame);
        }

        let (&lowest_seq, _) = self.queue.iter().next()?;
        if self.queue.len() <= self.config.target_depth_frames {
            return None;
        }

        if lowest_seq > self.next_expected_sequence {
            self.dropped_frames += lowest_seq - self.next_expected_sequence;
        } else {
            self.dropped_frames += 1;
        }

        let frame = self.queue.remove(&lowest_seq)?;
        self.next_expected_sequence = lowest_seq.saturating_add(1);
        Some(frame)
    }

    pub fn dropped_frames(&self) -> u64 {
        self.dropped_frames
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct LatencySummary {
    pub sample_count: usize,
    pub mean_ms: f32,
    pub p95_ms: f32,
    pub p99_ms: f32,
    pub max_ms: f32,
}

pub fn summarize_latency_ms(samples: &[f32]) -> LatencySummary {
    if samples.is_empty() {
        return LatencySummary {
            sample_count: 0,
            mean_ms: 0.0,
            p95_ms: 0.0,
            p99_ms: 0.0,
            max_ms: 0.0,
        };
    }

    let mut sorted = samples.to_vec();
    sorted.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
    let sample_count = sorted.len();
    let mean_ms = sorted.iter().sum::<f32>() / sample_count as f32;
    let p95_ms = percentile(&sorted, 0.95);
    let p99_ms = percentile(&sorted, 0.99);
    let max_ms = *sorted.last().unwrap_or(&0.0);

    LatencySummary {
        sample_count,
        mean_ms,
        p95_ms,
        p99_ms,
        max_ms,
    }
}

fn percentile(sorted: &[f32], p: f32) -> f32 {
    if sorted.is_empty() {
        return 0.0;
    }
    let idx = ((sorted.len() - 1) as f32 * p).round() as usize;
    sorted[idx.min(sorted.len() - 1)]
}
