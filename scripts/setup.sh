#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> Checking system tools"
for cmd in uv ffmpeg; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: '$cmd' is required but not installed." >&2
    exit 1
  fi
done

if command -v node >/dev/null 2>&1 || command -v deno >/dev/null 2>&1 || command -v bun >/dev/null 2>&1; then
  echo "  JS runtime found (for yt-dlp YouTube support)."
else
  echo "  Warning: no node/deno/bun found; YouTube downloads may need one (--js-runtimes)."
fi

if command -v nvidia-smi >/dev/null 2>&1; then
  echo "  GPU: $(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader | head -n 1)"
else
  echo "  Warning: nvidia-smi not found; inference will fall back to CPU."
fi

echo "==> Setting up main .venv (audio-separator, beat-this, lv-chordia)"
uv sync

echo "==> Setting up isolated .venv-whisperx"
if [ ! -x ".venv-whisperx/bin/python" ]; then
  uv venv .venv-whisperx --python 3.12
fi
if ! .venv-whisperx/bin/python -c "import whisperx" >/dev/null 2>&1; then
  uv pip install --python .venv-whisperx/bin/python whisperx
else
  echo "  whisperx already installed in .venv-whisperx."
fi

echo "==> Checking models/"
mkdir -p models

BEAT_CKPT="models/beat_this-final0.ckpt"
if [ ! -f "$BEAT_CKPT" ]; then
  echo "  Downloading Beat This! final0 checkpoint from HuggingFace mirror..."
  curl -fL -o "$BEAT_CKPT" "https://huggingface.co/oulianov/beat_this/resolve/main/final0.ckpt"
else
  echo "  Found $BEAT_CKPT."
fi

MDX_MODEL="models/UVR-MDX-NET-Inst_HQ_3.onnx"
if [ ! -f "$MDX_MODEL" ]; then
  if [ -f "$HOME/Downloads/UVR-MDX-NET-Inst_HQ_3.onnx" ]; then
    echo "  Copying UVR-MDX-NET-Inst_HQ_3.onnx from ~/Downloads..."
    cp "$HOME/Downloads/UVR-MDX-NET-Inst_HQ_3.onnx" "$MDX_MODEL"
  else
    echo "  Warning: $MDX_MODEL not found."
    echo "           Place UVR-MDX-NET-Inst_HQ_3.onnx in models/ before running 'vamp-cli separate'."
  fi
else
  echo "  Found $MDX_MODEL."
fi

echo "==> Installing vamp-cli launcher"
mkdir -p "$HOME/.local/bin"
if command -v ln >/dev/null 2>&1; then
  ln -sf "$ROOT_DIR/.venv/bin/vamp-cli" "$HOME/.local/bin/vamp-cli"
else
  cp "$ROOT_DIR/.venv/bin/vamp-cli" "$HOME/.local/bin/vamp-cli"
  chmod +x "$HOME/.local/bin/vamp-cli"
fi

echo "==> Verifying CLI"
"$ROOT_DIR/.venv/bin/vamp-cli" --version
if command -v vamp-cli >/dev/null 2>&1; then
  echo "  vamp-cli is available on PATH."
else
  echo "  Note: add ~/.local/bin to PATH to run 'vamp-cli' directly."
fi
echo "Done! Try: vamp-cli run \"https://youtu.be/...\"  (or a local audio file path)"
