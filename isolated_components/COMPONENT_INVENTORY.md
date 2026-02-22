# BetterFingers Voice Component Inventory

This inventory identifies voice pipeline components in the current BetterFingers codebase and maps the copied, bare-minimum isolates.

`voice-to-text` and `speech-to-text` refer to the same STT pipeline.

## Text-to-Speech (TTS) Components

Core runtime:
- `BetterFingers/tts_engine.py`
- `BetterFingers/utils.py` (runtime path/config helpers used by `tts_engine.py`)

Integration/wiring:
- `BetterFingers/main.py`
- `BetterFingers/hotkey_manager.py`
- `BetterFingers/preview_overlay.py`
- `BetterFingers/clipboard_capture.py`
- `BetterFingers/settings.py`
- `BetterFingers/settings_controls_mixin.py`
- `BetterFingers/settings_persistence_mixin.py`
- `BetterFingers/settings_tour_mixin.py`
- `BetterFingers/guided_tour.py`
- `BetterFingers/installer/BetterFingers.nsi`
- `BetterFingers/requirements.txt`

Primary tests:
- `BetterFingers/tests/test_tts_engine.py`
- `BetterFingers/tests/test_hotkey_manager_tts.py`
- `BetterFingers/tests/test_settings_help_read_button.py`
- `BetterFingers/tests/test_main_prefetch_models.py`

## Speech-to-Text (STT / Voice-to-Text) Components

Core runtime:
- `BetterFingers/transcriber.py`
- `BetterFingers/recorder.py`
- `BetterFingers/text_formatter.py`
- `BetterFingers/audio_gate.py`
- `BetterFingers/audio_ducker.py`
- `BetterFingers/utils.py` (profile/config loading used by STT runtime)

Integration/wiring:
- `BetterFingers/main.py`
- `BetterFingers/server.py`
- `BetterFingers/settings.py`
- `BetterFingers/settings_controls_mixin.py`
- `BetterFingers/settings_persistence_mixin.py`
- `BetterFingers/overlay.py`
- `BetterFingers/guided_tour.py`
- `BetterFingers/installer/BetterFingers.nsi`
- `BetterFingers/docs/HARDWARE_GUIDE.md`
- `BetterFingers/requirements.txt`

Primary tests:
- `BetterFingers/tests/test_transcriber_lifecycle.py`
- `BetterFingers/tests/test_transcriber_hallucination.py`
- `BetterFingers/tests/test_audio_gate.py`
- `BetterFingers/tests/test_settings_whisper_model_manager.py`
- `BetterFingers/tests/test_settings_model_catalog.py`

## Bare-Minimum Isolates Added

- `BetterFingers/isolated_components/text_to_speech_bare`
- `BetterFingers/isolated_components/speech_to_text_bare`

These isolates are copies of existing BetterFingers runtime modules only and intentionally do not include `model_manager.py`.
