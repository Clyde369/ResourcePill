#!/bin/sh
# Once per Mac: the accurate pass for Afrikaans and English. About 3 GB is downloaded and 1 GB kept.
#   - whisper.cpp from Homebrew (it uses the Mac's GPU)
#   - Fluister Turbo by DigiPhyte (MIT), Whisper large-v3-turbo tuned for Afrikaans and South African
#     English, made into a whisper.cpp model and shrunk to 5 bits (574 MB)
#   - whisper.cpp's voice detector, so silence is skipped
set -eu
here=$(cd "$(dirname "$0")" && pwd)
command -v whisper-cli >/dev/null || brew install whisper-cpp
models="$HOME/Library/Application Support/ResourcePill/models/fluister-turbo"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# pinned to the versions this was tested with
curl -fL --proto =https -o "$work/base.bin" https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin
curl -fL --proto =https -o "$work/model.safetensors" https://huggingface.co/digiphyte/fluister-turbo-transformers/resolve/94dbef6845e20b9eb8ee4077a8a3e14b38be80b5/model.safetensors
python3 -m venv "$work/venv"
"$work/venv/bin/pip" -q install numpy
"$work/venv/bin/python" "$here/make-fluister.py" "$work/base.bin" "$work/model.safetensors" "$work/f16.bin"
mkdir -p "$models"
whisper-quantize "$work/f16.bin" "$models/ggml-fluister-turbo-q5_0.bin" q5_0 >/dev/null
curl -fL --proto =https -o "$models/ggml-silero-v5.1.2.bin" https://huggingface.co/ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b/ggml-silero-v5.1.2.bin
echo "Ready: $models"
