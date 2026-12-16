#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

PYTHON_BIN="/opt/homebrew/bin/python3.12"
if [[ ! -x "${PYTHON_BIN}" ]]; then
  PYTHON_BIN="$(command -v python3)"
fi

echo "==> Creating virtual environment with ${PYTHON_BIN}..."
"${PYTHON_BIN}" -m venv .venv
source .venv/bin/activate

echo "==> Installing AEROPILOT with FastAPI, Pydantic, WebSockets, google-genai, and pytest..."
pip install --upgrade pip
pip install -e ".[all]"

echo "==> Running full automated test suite..."
pytest -v

echo "==> Building native Swift 6 AeroPilot.app..."
make build-app

echo "==> Installation complete!"
echo "Activate venv: source .venv/bin/activate"
echo "Launch app:    open app/build/AeroPilot.app"
