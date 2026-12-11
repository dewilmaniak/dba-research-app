#!/bin/bash
# Double-click this file in Finder to start the app (macOS).
cd "$(dirname "$0")"
if [ ! -d .venv ]; then
  echo "First start: setting up Python environment…"
  python3 -m venv .venv
  .venv/bin/pip install -q --upgrade pip
fi
# skip pip when everything is installed (starts offline too); otherwise install quickly
if ! .venv/bin/python -c "import fastapi, uvicorn, httpx, dotenv, multipart, pypdf, reportlab" >/dev/null 2>&1 \
   || ! cmp -s requirements.txt .venv/.requirements.stamp; then
  .venv/bin/pip install -q --disable-pip-version-check --retries 1 --timeout 10 -r requirements.txt \
    && cp requirements.txt .venv/.requirements.stamp \
    || echo "pip install failed, trying to start with the installed packages…"
fi
if [ ! -f .env ]; then
  cp .env.example .env
  echo "Created .env – please fill in your API keys, then start again."
  open -e .env
  exit 0
fi
.venv/bin/python -m app.main
