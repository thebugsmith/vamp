# vamp

CLI-first song analysis prototype (audio separation now; chord recognition, key detection, lyrics alignment, live playback, and optional browser UI next).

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

## Usage

One-command end-to-end run from a YouTube link or Spotify track link (downloads audio via YouTube, separates, extracts beats/chords/lyrics, fetches LRCLIB lyrics, merges, and opens the browser viewer — caching every stage):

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
