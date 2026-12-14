#!/usr/bin/env bash
# One-time setup for zoomscribe on macOS.
set -euo pipefail

if ! command -v brew >/dev/null 2>&1; then
  echo "Homebrew is required: https://brew.sh" >&2
  exit 1
fi

brew install ffmpeg
brew install --cask blackhole-2ch

DIR="$(cd "$(dirname "$0")" && pwd)"
python3 -m venv "$DIR/.venv"
# av 19 dropped the metadata_errors argument that faster-whisper 1.2.1 passes
"$DIR/.venv/bin/pip" install --upgrade pip faster-whisper "av<19"

mkdir -p "${ZOOMSCRIBE_HOME:-$HOME/ZoomScribe}"

cat <<MSG

Installed. Two manual steps remain (see README.md, section 2):
  1. Audio MIDI Setup: create a Multi-Output Device (your speakers + BlackHole 2ch).
  2. Zoom > Settings > Audio > Speaker: choose that Multi-Output Device.
Then run:  $DIR/.venv/bin/python $DIR/zoomscribe.py test
MSG
