# vamp

![Vamp](docs/brand/brand-banner.png)

Vamp turns a song into a synced chord and lyric sheet, from the audio analysis engine to the player app.

The project includes a Python CLI that separates stems, detects beats, key/time signature, chords and synced lyrics, an HTTP/SSE server for remote analysis and library sync, and a Flutter app for Android and Linux with offline playback, synced lyrics, chord diagrams and practice tools.

## Features

- Audio separation into instrumental and vocal stems
- Beat, BPM, time signature, key and capo detection
- Rich chord recognition with triads, `maj7`, `min7`, `7`, `6`, `sus`, `dim` and `aug` names
- Synced LRCLIB lyrics with forced word-level alignment on vocals
- Word-timed chord placement and merged `song.json` charts
- Local analysis server with LAN discovery, URL/audio upload, SSE progress and library sync
- Android and Linux app with offline library, synced lyrics, chord diagrams, key/capo controls, speed, A-B loop and 5-second seek

## Setup

Run the one-step setup script (idempotent):

```bash
./scripts/setup.sh
```

Or manually:
- Python 3.12 managed with `uv`
- Dependencies installed via `uv sync` (`audio-separator[gpu]`, `beat-this`, `lv-chordia`, `librosa<1.0` for `audioread` compatibility, `nvidia-curand` for ONNX Runtime CUDA)
- WhisperX lives in an isolated `.venv-whisperx` (gitignored) so its pinned PyTorch 2.8 / CUDA 12 / CPU `onnxruntime` deps don't conflict with the main CUDA 13 environment
- Local models stored in `models/` (`UVR-MDX-NET-Inst_HQ_3.onnx`, `beat_this-final0.ckpt`, gitignored)

## Run the app server

Start the server that powers URL/audio analysis and song sync in the app:

```bash
uv run vamp serve --host 0.0.0.0 --port 8765
```

The server listens on port `8765`, advertises itself on the local network for app discovery, and reads/writes analyzed songs in `outputs/`. Override paths or the port if needed:

```bash
uv run vamp serve --host 0.0.0.0 --port 8765 -o outputs --samples-dir samples
```

In the app, open the Upload & Sync tab to pick a discovered server or enter `http://<server-ip>:8765`, then submit a link/audio file for analysis or sync finished songs to the device.

## App

Download the latest Android APK and Linux desktop build from [GitHub Releases](https://github.com/thebugsmith/vamp/releases).

Build from source:

```bash
cd mobile
flutter pub get
flutter run -d linux
flutter build linux --release
flutter build apk --release
```

Android output: `mobile/build/app/outputs/flutter-apk/app-release.apk`.

Linux output: `mobile/build/linux/x64/release/bundle/vamp`.

## CLI usage

One-command end-to-end run from a YouTube link or Spotify track link (downloads audio via YouTube, separates, extracts beats/chords/lyrics, fetches LRCLIB lyrics, merges, and opens the browser viewer, caching every stage):

```bash
uv run vamp run "https://youtu.be/..." --language hi
uv run vamp run "https://open.spotify.com/track/..."
uv run vamp run "https://youtu.be/..." --no-view --capo
```

Separate a song into instrumental and vocal stems:

```bash
uv run vamp separate path/to/song.mp3
```

Run the full analysis pipeline (beats → chords → lyrics → merged `song.json` + terminal chord sheet):

```bash
uv run vamp analyze outputs/song_Instrumental.wav outputs/song_Vocals.wav -o outputs/song.json --auto-lyrics --capo
```

Or run each stage individually:

```bash
uv run vamp beats outputs/song_Instrumental.wav -o outputs/beats.json
uv run vamp chords outputs/song_Instrumental.wav --beats outputs/beats.json -o outputs/chords.json
uv run vamp lyrics outputs/song_Vocals.wav -o outputs/lyrics.json --model small --compute-type int8
uv run vamp fetch-lyrics --audio samples/song.webm -o lyrics/song.txt
uv run vamp merge --beats outputs/beats.json --chords outputs/chords.json --lyrics outputs/lyrics.json --lyrics-file lyrics/song.txt -o outputs/song.json --print-sheet
```

Open the synced browser viewer (aligned chords + lyrics, real-time word/chord highlighting, capo toggle, click-to-seek):

```bash
uv run vamp view outputs/song.json samples/song.webm
```

Common separation options:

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
