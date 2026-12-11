"""Run the app in its own native window (macOS WKWebView via pywebview) instead of a browser tab."""
from __future__ import annotations

import logging
import os
import socket
import sys
import threading
import time

from .config import RESOURCE_DIR, settings

APP_NAME = "DBA Research"
ICON = RESOURCE_DIR / "assets" / "icon.png"


def _port_open(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.settimeout(0.3)
        return s.connect_ex(("127.0.0.1", port)) == 0


def _start_server() -> None:
    import uvicorn

    from .main import app

    config = uvicorn.Config(app, host="127.0.0.1", port=settings.port, log_level="warning")
    threading.Thread(target=uvicorn.Server(config).run, daemon=True).start()


def _mac_branding() -> None:
    """Show the app's own name and icon in the Dock and menu bar instead of 'Python'."""
    if sys.platform != "darwin":
        return
    try:
        from AppKit import NSApplication, NSImage  # type: ignore[import-not-found]
        from Foundation import NSBundle  # type: ignore[import-not-found]

        info = NSBundle.mainBundle().infoDictionary()
        info["CFBundleName"] = APP_NAME
        info["CFBundleDisplayName"] = APP_NAME
        if ICON.exists():
            img = NSImage.alloc().initWithContentsOfFile_(str(ICON))
            NSApplication.sharedApplication().setApplicationIconImage_(img)
    except Exception:  # noqa: BLE001 - purely cosmetic
        logging.getLogger("dba").debug("mac branding failed", exc_info=True)


def main() -> None:
    import webview

    if not _port_open(settings.port):
        _start_server()
        for _ in range(100):
            if _port_open(settings.port):
                break
            time.sleep(0.1)

    if os.getenv("DBA_SMOKE_TEST"):  # used by CI: check the bundled server works, no window
        import httpx

        ok = httpx.get(f"http://127.0.0.1:{settings.port}/api/status", timeout=10).status_code == 200
        ok = ok and httpx.get(f"http://127.0.0.1:{settings.port}/", timeout=10).status_code == 200
        print("smoke test", "passed" if ok else "FAILED", flush=True)
        os._exit(0 if ok else 1)

    _mac_branding()
    webview.settings["OPEN_EXTERNAL_LINKS_IN_BROWSER"] = True
    webview.create_window(
        APP_NAME,
        f"http://localhost:{settings.port}/",
        width=1400,
        height=900,
        min_size=(900, 600),
        text_select=True,
    )
    webview.start()
    os._exit(0)  # stop the server thread when the window closes


def run() -> None:
    log_file = settings.data_dir / "app.log"
    log_file.parent.mkdir(parents=True, exist_ok=True)
    logging.basicConfig(filename=log_file, level=logging.INFO)
    main()


if __name__ == "__main__":
    run()
