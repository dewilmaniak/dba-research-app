#!/bin/bash
# Double-click this file in Finder to start the app (macOS).
cd "$(dirname "$0")"
if [ ! -d .venv ]; then
  echo "First start: setting up Python environment…"
  python3 -m venv .venv
  .venv/bin/pip install -q --upgrade pip
fi
.venv/bin/pip install -q -r requirements.txt
if [ ! -f .env ]; then
  cp .env.example .env
  echo "Created .env – please fill in your API keys, then start again."
  open -e .env
  exit 0
fi
.venv/bin/python -m app.main
