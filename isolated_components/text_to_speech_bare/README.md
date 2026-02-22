# Text-to-Speech Bare Copy

This folder is a bone-stock, bare-minimum TTS isolate copied from BetterFingers source.

Copied runtime files:
- `tts_engine.py`
- `utils.py`

Notes:
- These are direct copies from the main codebase (no edits to source files were required).
- This isolate intentionally excludes `model_manager.py`.
- `tts_engine.py` supports Kokoro/kokoro-onnx and Windows SAPI fallback.
