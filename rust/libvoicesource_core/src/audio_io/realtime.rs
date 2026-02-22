use super::{AudioPipelineConfig, AudioPipelineError, RealtimeSnapshot};
use crate::audio_codec::FrameKind;
use crate::audio_codec::{frame_samples_for_duration, is_supported_opus_sample_rate};
use crate::chaff::{ChaffProfile, ChaffScheduler};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{FromSample, Sample, SampleFormat, SizedSample, Stream, StreamConfig};
use opus::{
    Application as OpusApplication, Bitrate as OpusBitrate, Channels as OpusChannels,
    Decoder as OpusDecoder, Encoder as OpusEncoder,
};
use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;
use tracing::warn;

pub(super) struct RealtimeRuntime {
    _input_stream: Stream,
    _output_stream: Stream,
    stats: Arc<RealtimeStats>,
    control: Arc<RealtimeControl>,
    opus_frame_samples: usize,
}

impl RealtimeRuntime {
    pub(super) fn snapshot(&self) -> RealtimeSnapshot {
        self.stats.snapshot(self.opus_frame_samples)
    }

    pub(super) fn set_mute(&self, muted: bool) {
        self.control.set_mute(muted);
    }

    pub(super) fn set_gain(&self, gain: f32) {
        self.control.set_gain(gain);
    }
}

#[derive(Debug)]
struct RealtimeShared {
    capture_buffer: Mutex<Vec<f32>>,
    packet_queue: Mutex<VecDeque<RealtimePacket>>,
    queue_max_frames: usize,
}

impl RealtimeShared {
    fn new(queue_max_frames: usize) -> Self {
        Self {
            capture_buffer: Mutex::new(Vec::new()),
            packet_queue: Mutex::new(VecDeque::new()),
            queue_max_frames,
        }
    }
}

#[derive(Debug, Clone)]
struct RealtimePacket {
    payload: Vec<u8>,
    payload_len: usize,
    capture_instant: Instant,
    kind: FrameKind,
}

#[derive(Debug, Default)]
struct RealtimeStats {
    captured_frames: AtomicU64,
    played_frames: AtomicU64,
    dropped_frames: AtomicU64,
    chaff_frames: AtomicU64,
    latency_samples_ms: Mutex<Vec<f32>>,
}

impl RealtimeStats {
    fn snapshot(&self, opus_frame_samples: usize) -> RealtimeSnapshot {
        let latency_samples_ms = self
            .latency_samples_ms
            .lock()
            .map(|samples| samples.clone())
            .unwrap_or_default();
        RealtimeSnapshot {
            captured_frames: self.captured_frames.load(Ordering::Relaxed),
            played_frames: self.played_frames.load(Ordering::Relaxed),
            dropped_frames: self.dropped_frames.load(Ordering::Relaxed),
            chaff_frames: self.chaff_frames.load(Ordering::Relaxed),
            latency_samples_ms,
            opus_frame_samples,
        }
    }
}

#[derive(Debug)]
struct RealtimeControl {
    muted: AtomicBool,
    gain_bits: AtomicU32,
}

impl RealtimeControl {
    fn new(muted: bool, gain: f32) -> Self {
        Self {
            muted: AtomicBool::new(muted),
            gain_bits: AtomicU32::new(gain.to_bits()),
        }
    }

    fn is_muted(&self) -> bool {
        self.muted.load(Ordering::Relaxed)
    }

    fn set_mute(&self, muted: bool) {
        self.muted.store(muted, Ordering::Relaxed);
    }

    fn gain(&self) -> f32 {
        f32::from_bits(self.gain_bits.load(Ordering::Relaxed))
    }

    fn set_gain(&self, gain: f32) {
        self.gain_bits.store(gain.to_bits(), Ordering::Relaxed);
    }
}

#[derive(Clone, Copy)]
enum StreamDirection {
    Input,
    Output,
}

impl StreamDirection {
    fn label(self) -> &'static str {
        match self {
            Self::Input => "input",
            Self::Output => "output",
        }
    }
}

struct StreamSelection {
    config: StreamConfig,
    sample_format: SampleFormat,
}

pub(super) fn start_realtime_runtime(
    config: &AudioPipelineConfig,
    initial_mute: bool,
    initial_gain: f32,
) -> Result<RealtimeRuntime, AudioPipelineError> {
    let host = cpal::default_host();
    let input_device = host.default_input_device().ok_or_else(|| {
        AudioPipelineError::BackendInit("no default input audio device".to_string())
    })?;
    let output_device = host.default_output_device().ok_or_else(|| {
        AudioPipelineError::BackendInit("no default output audio device".to_string())
    })?;

    let input_selection = choose_stream_config(&input_device, StreamDirection::Input)?;
    let output_selection = choose_stream_config(&output_device, StreamDirection::Output)?;

    let input_sample_rate = input_selection.config.sample_rate;
    let opus_frame_samples =
        frame_samples_for_duration(input_sample_rate, config.frame_duration_ms).ok_or_else(
            || {
                AudioPipelineError::BackendInit(format!(
                    "frame duration {}ms is incompatible with sample rate {}",
                    config.frame_duration_ms, input_sample_rate
                ))
            },
        )?;

    let normalized_payload_bytes = config.chaff_profile.normalized_payload_bytes;
    if normalized_payload_bytes == 0 {
        return Err(AudioPipelineError::BackendInit(
            "normalized payload bytes must be greater than zero".to_string(),
        ));
    }

    let queue_max_frames = config.jitter_buffer.max_frames.max(1);
    let shared = Arc::new(RealtimeShared::new(queue_max_frames));
    let stats = Arc::new(RealtimeStats::default());
    let control = Arc::new(RealtimeControl::new(initial_mute, initial_gain));

    let input_stream = match input_selection.sample_format {
        SampleFormat::F32 => build_input_stream::<f32>(
            &input_device,
            &input_selection.config,
            shared.clone(),
            stats.clone(),
            control.clone(),
            opus_frame_samples,
            normalized_payload_bytes,
            config.chaff_profile,
        )?,
        SampleFormat::I16 => build_input_stream::<i16>(
            &input_device,
            &input_selection.config,
            shared.clone(),
            stats.clone(),
            control.clone(),
            opus_frame_samples,
            normalized_payload_bytes,
            config.chaff_profile,
        )?,
        SampleFormat::U16 => build_input_stream::<u16>(
            &input_device,
            &input_selection.config,
            shared.clone(),
            stats.clone(),
            control.clone(),
            opus_frame_samples,
            normalized_payload_bytes,
            config.chaff_profile,
        )?,
        sample_format => {
            return Err(AudioPipelineError::BackendInit(format!(
                "unsupported realtime input sample format: {sample_format}"
            )));
        }
    };

    let output_stream = match output_selection.sample_format {
        SampleFormat::F32 => build_output_stream::<f32>(
            &output_device,
            &output_selection.config,
            shared,
            stats.clone(),
        )?,
        SampleFormat::I16 => build_output_stream::<i16>(
            &output_device,
            &output_selection.config,
            shared,
            stats.clone(),
        )?,
        SampleFormat::U16 => build_output_stream::<u16>(
            &output_device,
            &output_selection.config,
            shared,
            stats.clone(),
        )?,
        sample_format => {
            return Err(AudioPipelineError::BackendInit(format!(
                "unsupported realtime output sample format: {sample_format}"
            )));
        }
    };

    input_stream
        .play()
        .map_err(|error| AudioPipelineError::StreamStart(error.to_string()))?;
    output_stream
        .play()
        .map_err(|error| AudioPipelineError::StreamStart(error.to_string()))?;

    Ok(RealtimeRuntime {
        _input_stream: input_stream,
        _output_stream: output_stream,
        stats,
        control,
        opus_frame_samples,
    })
}

fn choose_stream_config(
    device: &cpal::Device,
    direction: StreamDirection,
) -> Result<StreamSelection, AudioPipelineError> {
    let default_config = match direction {
        StreamDirection::Input => device
            .default_input_config()
            .map_err(|error| AudioPipelineError::BackendInit(error.to_string()))?,
        StreamDirection::Output => device
            .default_output_config()
            .map_err(|error| AudioPipelineError::BackendInit(error.to_string()))?,
    };

    if sample_format_supported(default_config.sample_format())
        && is_supported_opus_sample_rate(default_config.sample_rate())
    {
        let sample_format = default_config.sample_format();
        return Ok(StreamSelection {
            config: default_config.into(),
            sample_format,
        });
    }

    let supported_configs = match direction {
        StreamDirection::Input => device
            .supported_input_configs()
            .map_err(|error| AudioPipelineError::BackendInit(error.to_string()))?
            .collect::<Vec<_>>(),
        StreamDirection::Output => device
            .supported_output_configs()
            .map_err(|error| AudioPipelineError::BackendInit(error.to_string()))?
            .collect::<Vec<_>>(),
    };

    for range in supported_configs {
        let sample_format = range.sample_format();
        if !sample_format_supported(sample_format) {
            continue;
        }

        for sample_rate in [48_000, 24_000, 16_000, 12_000, 8_000] {
            if sample_rate >= range.min_sample_rate() && sample_rate <= range.max_sample_rate() {
                let selected = range.with_sample_rate(sample_rate);
                return Ok(StreamSelection {
                    config: selected.into(),
                    sample_format,
                });
            }
        }
    }

    Err(AudioPipelineError::BackendInit(format!(
        "no {} stream config supports Opus rates (8k/12k/16k/24k/48k) with f32/i16/u16 samples",
        direction.label()
    )))
}

fn sample_format_supported(sample_format: SampleFormat) -> bool {
    matches!(
        sample_format,
        SampleFormat::F32 | SampleFormat::I16 | SampleFormat::U16
    )
}

fn build_input_stream<T>(
    device: &cpal::Device,
    config: &StreamConfig,
    shared: Arc<RealtimeShared>,
    stats: Arc<RealtimeStats>,
    control: Arc<RealtimeControl>,
    opus_frame_samples: usize,
    normalized_payload_bytes: usize,
    chaff_profile: ChaffProfile,
) -> Result<Stream, AudioPipelineError>
where
    T: SizedSample + Sample + Copy + Send + 'static,
    f32: FromSample<T>,
{
    let mut encoder = OpusEncoder::new(
        config.sample_rate,
        OpusChannels::Mono,
        OpusApplication::Voip,
    )
    .map_err(|error| AudioPipelineError::OpusCodec(error.to_string()))?;
    encoder
        .set_bitrate(OpusBitrate::Bits(32_000))
        .map_err(|error| AudioPipelineError::OpusCodec(error.to_string()))?;

    let input_channels = config.channels as usize;
    let mut frame_tick = 0u64;
    let mut chaff_scheduler = ChaffScheduler::new(chaff_profile);

    let err_stats = stats.clone();
    device
        .build_input_stream(
            config,
            move |data: &[T], _: &cpal::InputCallbackInfo| {
                process_input_chunk(
                    data,
                    input_channels,
                    opus_frame_samples,
                    normalized_payload_bytes,
                    &shared,
                    &stats,
                    &control,
                    &mut encoder,
                    &mut chaff_scheduler,
                    &mut frame_tick,
                );
            },
            move |error| {
                warn!("realtime input stream error: {error}");
                err_stats.dropped_frames.fetch_add(1, Ordering::Relaxed);
            },
            None,
        )
        .map_err(|error| AudioPipelineError::StreamBuild(error.to_string()))
}

fn build_output_stream<T>(
    device: &cpal::Device,
    config: &StreamConfig,
    shared: Arc<RealtimeShared>,
    stats: Arc<RealtimeStats>,
) -> Result<Stream, AudioPipelineError>
where
    T: SizedSample + Sample + FromSample<f32> + Copy + Send + 'static,
{
    let mut decoder = OpusDecoder::new(config.sample_rate, OpusChannels::Mono)
        .map_err(|error| AudioPipelineError::OpusCodec(error.to_string()))?;
    let mut decode_buffer = vec![0i16; 5_760];
    let mut playback_buffer = VecDeque::<f32>::new();
    let output_channels = config.channels as usize;

    let err_stats = stats.clone();
    device
        .build_output_stream(
            config,
            move |data: &mut [T], _: &cpal::OutputCallbackInfo| {
                process_output_chunk(
                    data,
                    output_channels,
                    &shared,
                    &stats,
                    &mut decoder,
                    &mut decode_buffer,
                    &mut playback_buffer,
                );
            },
            move |error| {
                warn!("realtime output stream error: {error}");
                err_stats.dropped_frames.fetch_add(1, Ordering::Relaxed);
            },
            None,
        )
        .map_err(|error| AudioPipelineError::StreamBuild(error.to_string()))
}

#[allow(clippy::too_many_arguments)]
fn process_input_chunk<T>(
    data: &[T],
    input_channels: usize,
    opus_frame_samples: usize,
    normalized_payload_bytes: usize,
    shared: &Arc<RealtimeShared>,
    stats: &Arc<RealtimeStats>,
    control: &Arc<RealtimeControl>,
    encoder: &mut OpusEncoder,
    chaff_scheduler: &mut ChaffScheduler,
    frame_tick: &mut u64,
) where
    T: Sample + Copy,
    f32: FromSample<T>,
{
    if input_channels == 0 {
        stats.dropped_frames.fetch_add(1, Ordering::Relaxed);
        return;
    }

    let mut capture_buffer = match shared.capture_buffer.lock() {
        Ok(buffer) => buffer,
        Err(_) => {
            stats.dropped_frames.fetch_add(1, Ordering::Relaxed);
            return;
        }
    };

    for frame in data.chunks(input_channels) {
        if frame.is_empty() {
            continue;
        }
        let mut mono = 0.0f32;
        for sample in frame {
            mono += f32::from_sample(*sample);
        }
        mono /= frame.len() as f32;
        capture_buffer.push(mono);
    }

    while capture_buffer.len() >= opus_frame_samples {
        let input_frame = capture_buffer
            .drain(0..opus_frame_samples)
            .collect::<Vec<f32>>();
        *frame_tick = frame_tick.saturating_add(1);

        let muted = control.is_muted();
        let emit_chaff = muted && chaff_scheduler.should_emit(*frame_tick);
        if muted && !emit_chaff {
            continue;
        }

        let frame_kind = if muted {
            FrameKind::Chaff
        } else {
            FrameKind::Voice
        };

        let mut pcm = vec![0i16; opus_frame_samples];
        if frame_kind == FrameKind::Voice {
            let gain = control.gain();
            for (src, dst) in input_frame.iter().zip(pcm.iter_mut()) {
                let scaled = (src * gain).clamp(-1.0, 1.0);
                *dst = (scaled * i16::MAX as f32) as i16;
            }
        }

        let mut packet = vec![0u8; normalized_payload_bytes];
        let encoded_len = match encoder.encode(&pcm, &mut packet) {
            Ok(encoded_len) => encoded_len,
            Err(error) => {
                warn!("opus encode failure: {error}");
                stats.dropped_frames.fetch_add(1, Ordering::Relaxed);
                continue;
            }
        };

        if encoded_len == 0 || encoded_len > normalized_payload_bytes {
            stats.dropped_frames.fetch_add(1, Ordering::Relaxed);
            continue;
        }

        packet[encoded_len..].fill(0);
        if frame_kind == FrameKind::Voice {
            stats.captured_frames.fetch_add(1, Ordering::Relaxed);
        } else {
            stats.chaff_frames.fetch_add(1, Ordering::Relaxed);
        }

        let mut queue = match shared.packet_queue.lock() {
            Ok(queue) => queue,
            Err(_) => {
                stats.dropped_frames.fetch_add(1, Ordering::Relaxed);
                continue;
            }
        };

        if queue.len() >= shared.queue_max_frames {
            queue.pop_front();
            stats.dropped_frames.fetch_add(1, Ordering::Relaxed);
        }

        queue.push_back(RealtimePacket {
            payload: packet,
            payload_len: encoded_len,
            capture_instant: Instant::now(),
            kind: frame_kind,
        });
    }
}

fn process_output_chunk<T>(
    data: &mut [T],
    output_channels: usize,
    shared: &Arc<RealtimeShared>,
    stats: &Arc<RealtimeStats>,
    decoder: &mut OpusDecoder,
    decode_buffer: &mut [i16],
    playback_buffer: &mut VecDeque<f32>,
) where
    T: Sample + FromSample<f32> + Copy,
{
    if output_channels == 0 {
        stats.dropped_frames.fetch_add(1, Ordering::Relaxed);
        return;
    }

    let required_samples = data.len() / output_channels;
    while playback_buffer.len() < required_samples {
        let packet = {
            let mut queue = match shared.packet_queue.lock() {
                Ok(queue) => queue,
                Err(_) => {
                    stats.dropped_frames.fetch_add(1, Ordering::Relaxed);
                    break;
                }
            };
            queue.pop_front()
        };

        let Some(packet) = packet else {
            break;
        };

        let decoded_samples =
            match decoder.decode(&packet.payload[..packet.payload_len], decode_buffer, false) {
                Ok(decoded_samples) => decoded_samples,
                Err(error) => {
                    warn!("opus decode failure: {error}");
                    stats.dropped_frames.fetch_add(1, Ordering::Relaxed);
                    continue;
                }
            };

        if decoded_samples == 0 {
            continue;
        }

        for sample in decode_buffer.iter().take(decoded_samples) {
            playback_buffer.push_back(*sample as f32 / i16::MAX as f32);
        }

        stats.played_frames.fetch_add(1, Ordering::Relaxed);
        if packet.kind == FrameKind::Voice {
            if let Ok(mut latency_samples) = stats.latency_samples_ms.lock() {
                latency_samples.push(packet.capture_instant.elapsed().as_secs_f32() * 1_000.0);
            }
        }
    }

    for frame in data.chunks_mut(output_channels) {
        let mono_sample = playback_buffer.pop_front().unwrap_or(0.0).clamp(-1.0, 1.0);
        let sample = T::from_sample(mono_sample);
        for out in frame {
            *out = sample;
        }
    }
}
