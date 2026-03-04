# vamp

CLI-first song analysis prototype (audio separation now; chord recognition, key detection, lyrics alignment, live playback, and optional browser UI next).

## Setup

- Python 3.12 managed with `uv`
- Dependencies installed via `uv sync` (`audio-separator[gpu]`, `librosa<1.0` for `audioread` compatibility, `nvidia-curand` for ONNX Runtime CUDA)
- Local model stored at `models/UVR-MDX-NET-Inst_HQ_3.onnx` (gitignored)

## Usage

Separate a song into instrumental and vocal stems:

```bash
uv run vamp separate path/to/song.mp3
```

Common options:

```bash
uv run vamp separate path/to/song.mp3 -o outputs/ -f flac
uv run vamp separate path/to/song.mp3 --single-stem Instrumental
uv run vamp separate path/to/song.mp3 --segment-size 128 --denoise
```

You can also invoke `audio-separator` directly:

```bash
uv run audio-separator path/to/song.mp3 \
  --model_file_dir models \
  -m UVR-MDX-NET-Inst_HQ_3.onnx \
  --output_dir outputs
```
