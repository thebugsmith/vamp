# Vamp CLI reference

`vamp-cli` is the Python command-line tool behind Vamp. It handles audio separation, beat tracking, chord recognition, synced lyric alignment, song merging, the local app server and the synced browser viewer.

## Installation

Run the idempotent setup script from the repository root:

```bash
./scripts/setup.sh
```

It sets up:
- Python 3.12 managed with `uv`
- Main `.venv` with `audio-separator[gpu]`, `beat-this`, `lv-chordia`, `librosa<1.0` for `audioread` compatibility and `nvidia-curand` for ONNX Runtime CUDA
- Isolated `.venv-whisperx` with pinned PyTorch 2.8 / CUDA 12 deps so WhisperX does not conflict with the main CUDA 13 environment
- Local models in `models/` (`UVR-MDX-NET-Inst_HQ_3.onnx`, `beat_this-final0.ckpt`, gitignored)
- A `~/.local/bin/vamp-cli` launcher symlink

If `~/.local/bin` is not on your `PATH`, add it or run the CLI from the repo with `uv run vamp-cli`.

## One-command analysis

Run the full pipeline from a YouTube link or Spotify track link. It downloads audio via YouTube, separates stems, extracts beats, chords and lyrics, fetches LRCLIB lyrics, merges the chart and opens the browser viewer, caching every stage:

```bash
vamp-cli run "https://youtu.be/..." --language hi
vamp-cli run "https://open.spotify.com/track/..."
vamp-cli run "https://youtu.be/..." --no-view --capo
```

Common `run` flags: `-o DIR`, `--title`, `--language`, `--whisper-model`, `--compute-type`, `--lyrics-file TXT`, `--no-auto-lyrics`, `--no-romanize`, `--capo`, `--no-view`, `--port`, `--keep-stems`, `--force`.

## Separate stems

Separate a song into instrumental and vocal stems:

```bash
vamp-cli separate path/to/song.mp3
```

Common separation options:

```bash
vamp-cli separate path/to/song.mp3 -o outputs/ -f flac
vamp-cli separate path/to/song.mp3 --single-stem Instrumental
vamp-cli separate path/to/song.mp3 --segment-size 128 --denoise
```

You can also invoke `audio-separator` directly:

```bash
uv run audio-separator path/to/song.mp3 \
  --model_file_dir models \
  -m UVR-MDX-NET-Inst_HQ_3.onnx \
  --output_dir outputs
```

## Analyze or merge

Run the full pipeline from separated stems:

```bash
vamp-cli analyze outputs/song_Instrumental.wav outputs/song_Vocals.wav -o outputs/song.json --auto-lyrics --capo
```

Or run each stage individually:

```bash
vamp-cli beats outputs/song_Instrumental.wav -o outputs/beats.json
vamp-cli chords outputs/song_Instrumental.wav --beats outputs/beats.json -o outputs/chords.json
vamp-cli lyrics outputs/song_Vocals.wav -o outputs/lyrics.json --model small --compute-type int8
vamp-cli fetch-lyrics --audio samples/song.webm -o lyrics/song.txt
vamp-cli merge --beats outputs/beats.json --chords outputs/chords.json --lyrics outputs/lyrics.json --lyrics-file lyrics/song.txt -o outputs/song.json --print-sheet
```

Useful stage flags:

- `beats`: `-o JSON`, `--checkpoint`, `--device`, `--dbn`
- `chords`: `-o JSON`, `--beats JSON`, `--chord-dict` (`rich`, `clean`, `submission`, `ismir2017`, `full`), `--device`
- `lyrics`: `-o JSON`, `--model`, `--compute-type`, `--batch-size`, `--device`, `--language`
- `fetch-lyrics`: `[QUERY]`, `--track`, `--artist`, `--audio`, `-o TXT`, `--save-lrc`, `--overwrite`
- `merge`: `--beats JSON`, `--chords JSON`, `--lyrics JSON`, `--lyrics-file TXT`, `-o JSON`, `--title`, `--snap-window`, `--print-sheet`, `--capo`, `--no-romanize`
- `analyze`: `-o JSON`, `--title`, `--whisper-model`, `--compute-type`, `--capo`, `--language`, `--lyrics-file TXT`, `--auto-lyrics`, `--no-romanize`

## Viewer

Open the synced browser viewer with aligned chords and lyrics, real-time word and chord highlighting, capo toggle and click-to-seek:

```bash
vamp-cli view outputs/song.json samples/song.webm
```

Useful flags: `--port`, `--host`, `--no-open`.

## App server

Start the HTTP/SSE server used by the Android and Linux app for URL/audio analysis and library sync:

```bash
vamp-cli serve --host 0.0.0.0 --port 8765
```

The server advertises `_chordapi._tcp` over mDNS and reads analyzed song folders from `outputs/`. Override paths or the port:

```bash
vamp-cli serve --host 0.0.0.0 --port 8765 -o outputs --samples-dir samples
```

## Metadata and artwork

Refresh canonical song info, album art and cover metadata for existing outputs:

```bash
vamp-cli enrich [PATHS...] -o DIR --force-cover
```

## Help

Every subcommand has its own help output:

```bash
vamp-cli --help
vamp-cli run --help
vamp-cli serve --help
```
