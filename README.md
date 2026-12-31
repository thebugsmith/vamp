# vamp

![Vamp](docs/brand/brand-banner.png)

Vamp turns a song into a synced chord and lyric sheet you can play along with. The Android and Linux app plays your downloaded song library offline and connects to a Vamp analysis server for new song analysis and library sync.

| Library | Player | Upload & Sync |
| :---: | :---: | :---: |
| <img src="docs/screenshots/library.png" width="270" alt="Vamp library" /> | <img src="docs/screenshots/player.png" width="270" alt="Vamp player" /> | <img src="docs/screenshots/upload.png" width="270" alt="Vamp Upload & Sync" /> |

## What the app does

- Offline library with album art, artist, key, capo, BPM and favorites
- Synced player with word-timed lyrics and chord changes placed at the exact word position
- Guitar and ukulele chord diagrams with alternate voicings and strumming patterns
- Key, capo and transpose controls from the player header
- Speed control, A-B loop, 5-second skip buttons and desktop Space play/pause
- Daily light and dark themes with a hardware-inspired dark studio look
- Upload a YouTube/Spotify link or audio file to your analysis server and watch progress live
- Discover the server on LAN, browse its library and use Download all to sync new or updated songs
- LAN discovery falls back to direct localhost and subnet probes when mDNS is unavailable

## Download

Get the latest Android APK and Linux desktop bundle from [GitHub Releases](https://github.com/thebugsmith/vamp/releases).

- Android: install `vamp-android-*.apk`
- Linux: extract `vamp-linux-x64-*.tar.gz` and run `./vamp`

Open **Upload & Sync** to connect to your analysis server. When the app and server are on the same machine or local network it normally discovers the server automatically, or you can press **Scan LAN** or enter the server URL manually.

## Run the analysis server

The server runs the Python analysis stack: audio separation, beats, chords, synced lyrics, key detection and library sync.

Install the CLI and models once:

```bash
./scripts/setup.sh
```

The setup script installs dependencies and models, sets up the isolated WhisperX environment and links the `vamp-cli` command into `~/.local/bin`.

Start the server for the app:

```bash
vamp-cli serve --host 0.0.0.0 --port 8765
```

The server listens on port `8765`, advertises itself on the local network for app discovery and reads/writes analyzed songs in `outputs/`. Override the paths or port when needed:

```bash
vamp-cli serve --host 0.0.0.0 --port 8765 -o outputs --samples-dir samples
```

Then open **Upload & Sync** in the app to submit a link or audio file or sync finished songs to your device.

## Build the app

```bash
cd mobile
flutter pub get
flutter run -d linux
flutter build linux --release
flutter build apk --release
```

- Android output: `mobile/build/app/outputs/flutter-apk/app-release.apk`
- Linux output: `mobile/build/linux/x64/release/bundle/vamp`

Release signing, tag versioning and changelog steps are documented in [docs/release.md](docs/release.md).

## CLI

Vamp also includes `vamp-cli` for direct analysis and automation:

```bash
vamp-cli --help
vamp-cli run "https://youtu.be/..." --language hi --capo
vamp-cli serve --host 0.0.0.0 --port 8765
```

See [docs/cli.md](docs/cli.md) for the full CLI reference, stage-by-stage commands and options.
