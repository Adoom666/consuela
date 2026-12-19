#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR"

echo "=== Consuela 60-Second Setup ==="

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "ERROR: Consuela is a native macOS app (Apple Silicon recommended)."
  exit 1
fi

if ! command -v swiftc >/dev/null 2>&1; then
  echo "ERROR: Xcode Command Line Tools not found. Install with: xcode-select --install"
  exit 1
fi

PYTHON_BIN=""
for cand in python3.12 python3.11 python3; do
  if command -v "$cand" >/dev/null 2>&1; then
    PYTHON_BIN="$(command -v "$cand")"
    break
  fi
done
if [[ -z "$PYTHON_BIN" ]]; then
  echo "ERROR: Python 3.11+ is required (brew install python@3.12)."
  exit 1
fi

echo "1/3 Creating Python virtualenv (.venv) with $PYTHON_BIN..."
"$PYTHON_BIN" -m venv "$DIR/.venv"
"$DIR/.venv/bin/pip" install --upgrade pip -q
"$DIR/.venv/bin/pip" install -r "$DIR/requirements.txt"

echo "2/3 Compiling & signing native macOS app (/Applications/Consuela.app)..."
"$DIR/build_app.sh"

echo "3/3 Ready to roll!"
echo ""
echo "Next steps:"
echo "  1. Run:  ./start.sh"
echo "  2. Click the broom icon in your macOS menu bar -> Settings... (Cmd+,)"
echo "  3. Add your OpenRouter key + Home Assistant and/or Carnivore MCP token."
echo "  4. Grant Microphone & Speech permissions when macOS prompts, then say 'Consuela!' or 'Hey Kerry!'"
echo ""
echo "Want Ren & Stimpy too? Open Settings -> Characters -> Import and pick:"
echo "  $DIR/community-characters/ren/ren.consuelachar"
echo "  $DIR/community-characters/stimpy/stimpy.consuelachar"
