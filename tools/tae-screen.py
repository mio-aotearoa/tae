#!/usr/bin/env python3
"""tae-screen — display solid calibration patches on one or two screens.

Supports:
  - Desktop GUI windows (Tkinter) for single-screen (Case 1) or dual-screen (Case 2) setups.
  - LAN HTTP server (--serve) so any device with a browser (laptop, iPad, TV, second PC)
    can display a clean fullscreen white/gray/RGB reference or target patch.
"""

from __future__ import annotations

import argparse
import html
import socket
import sys
import threading
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse


PRESETS: dict[str, tuple[str, tuple[int, int, int]]] = {
    "w": ("White", (255, 255, 255)),
    "1": ("White (100%)", (255, 255, 255)),
    "2": ("Gray 80%", (204, 204, 204)),
    "3": ("Gray 50%", (128, 128, 128)),
    "4": ("Gray 20%", (51, 51, 51)),
    "5": ("Black (0%)", (0, 0, 0)),
    "r": ("Red", (255, 0, 0)),
    "g": ("Green", (0, 255, 0)),
    "b": ("Blue", (0, 0, 255)),
}


def parse_rgb(text: str) -> tuple[int, int, int]:
    parts = [p.strip() for p in text.split(",")]
    if len(parts) != 3:
        raise ValueError(f"expected r,g,b (0..255), got: {text!r}")
    vals = tuple(int(p) for p in parts)
    if any(v < 0 or v > 255 for v in vals):
        raise ValueError(f"RGB channels must be 0..255, got: {text!r}")
    return vals  # type: ignore[return-value]


def rgb_hex(rgb: tuple[int, int, int]) -> str:
    return f"#{rgb[0]:02x}{rgb[1]:02x}{rgb[2]:02x}"


def hud_fg(rgb: tuple[int, int, int]) -> str:
    luma = 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]
    return "#111111" if luma > 128 else "#eeeeee"


def local_ips() -> list[str]:
    ips: list[str] = []
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("192.0.2.1", 80))
            ip = s.getsockname()[0]
            if ip and ip not in ips:
                ips.append(ip)
    except OSError:
        pass
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if ip and not ip.startswith("127.") and ip not in ips:
                ips.append(ip)
    except OSError:
        pass
    return ips or ["127.0.0.1"]


def render_html(rgb: tuple[int, int, int], label: str) -> str:
    bg = rgb_hex(rgb)
    fg = hud_fg(rgb)
    safe_label = html.escape(label)
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>tae-screen — {safe_label}</title>
<style>
  html, body {{
    margin: 0; padding: 0; width: 100%; height: 100%;
    background: {bg}; color: {fg}; overflow: hidden;
    font-family: system-ui, -apple-system, sans-serif;
    user-select: none; cursor: pointer;
  }}
  #hud {{
    position: fixed; left: 16px; bottom: 16px;
    padding: 10px 14px; border-radius: 8px;
    background: rgba(0, 0, 0, 0.35); color: #fff;
    font-size: 13px; line-height: 1.45; backdrop-filter: blur(4px);
  }}
  #hud.hidden {{ display: none; }}
  #hud kbd {{
    display: inline-block; padding: 1px 5px; border-radius: 4px;
    background: rgba(255,255,255,0.2); font-family: monospace;
  }}
</style>
</head>
<body>
<div id="hud">
  <div><strong id="lbl">{safe_label}</strong> · <span id="val">RGB {rgb[0]}, {rgb[1]}, {rgb[2]}</span></div>
  <div><kbd>Click</kbd> / <kbd>F</kbd> fullscreen · <kbd>Space</kbd> hide HUD · <kbd>W</kbd>/<kbd>1-5</kbd>/<kbd>R</kbd>/<kbd>G</kbd>/<kbd>B</kbd> patches</div>
</div>
<script>
  const hud = document.getElementById('hud');
  const val = document.getElementById('val');
  const presets = {{
    w: [255,255,255], '1': [255,255,255], '2': [204,204,204],
    '3': [128,128,128], '4': [51,51,51], '5': [0,0,0],
    r: [255,0,0], g: [0,255,0], b: [0,0,255]
  }};
  function setRgb(c) {{
    document.documentElement.style.background = `rgb(${{c[0]}},${{c[1]}},${{c[2]}})`;
    document.body.style.background = `rgb(${{c[0]}},${{c[1]}},${{c[2]}})`;
    val.textContent = `RGB ${{c[0]}}, ${{c[1]}}, ${{c[2]}}`;
  }}
  function toggleFull() {{
    if (!document.fullscreenElement) {{
      document.documentElement.requestFullscreen?.().catch(() => {{}});
    }} else {{
      document.exitFullscreen?.().catch(() => {{}});
    }}
  }}
  document.addEventListener('click', () => {{
    if (!document.fullscreenElement) {{ toggleFull(); hud.classList.add('hidden'); }}
    else {{ hud.classList.toggle('hidden'); }}
  }});
  document.addEventListener('keydown', (e) => {{
    const k = e.key.toLowerCase();
    if (k === 'f') toggleFull();
    else if (k === ' ') {{ e.preventDefault(); hud.classList.toggle('hidden'); }}
    else if (presets[k]) setRgb(presets[k]);
  }});
</script>
</body>
</html>
"""


def make_handler(default_rgb: tuple[int, int, int], default_label: str):
    class PatchHandler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args) -> None:  # noqa: A002
            pass

        def do_GET(self) -> None:
            parsed = urlparse(self.path)
            qs = parse_qs(parsed.query)
            rgb = default_rgb
            if "rgb" in qs:
                try:
                    rgb = parse_rgb(qs["rgb"][0])
                except ValueError:
                    self.send_error(400, "invalid rgb parameter")
                    return
            label = qs.get("label", [default_label])[0]
            if parsed.path in ("/", "/ref", "/reference", "/target"):
                if parsed.path in ("/ref", "/reference") and "label" not in qs:
                    label = "REFERENCE"
                elif parsed.path == "/target" and "label" not in qs:
                    label = "TARGET"
                payload = render_html(rgb, label).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
                return
            self.send_error(404, "not found")

    return PatchHandler


def run_server(host: str, port: int, rgb: tuple[int, int, int], label: str) -> int:
    server = HTTPServer((host, port), make_handler(rgb, label))
    actual_port = server.server_port
    hosts = local_ips() if host in ("0.0.0.0", "") else [host]
    print("tae-screen web patch server running (Ctrl-C to stop):", file=sys.stderr)
    for ip in hosts:
        print(f"  Reference screen: http://{ip}:{actual_port}/reference", file=sys.stderr)
        print(f"  Target screen:    http://{ip}:{actual_port}/target", file=sys.stderr)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


def run_gui(rgb: tuple[int, int, int], label: str, windows: int, fullscreen: bool, hide_hud: bool) -> int:
    try:
        import tkinter as tk
    except ImportError as exc:
        print(
            f"tae-screen: tkinter is unavailable ({exc}); use --serve to open patches in a browser instead.",
            file=sys.stderr,
        )
        return 1

    root = tk.Tk()
    root.withdraw()
    open_windows: list[tk.Toplevel] = []

    def spawn_window(win_label: str, offset: int) -> None:
        win = tk.Toplevel(root)
        win.title(f"tae-screen — {win_label}")
        win.geometry(f"800x600+{80 + offset * 60}+{80 + offset * 40}")
        state = {"rgb": rgb, "fs": fullscreen, "hud": not hide_hud}

        hud_var = tk.StringVar()
        hud = tk.Label(
            win,
            textvariable=hud_var,
            justify="left",
            padx=12,
            pady=8,
            font=("TkDefaultFont", 11),
        )

        def refresh() -> None:
            c = state["rgb"]
            bg = rgb_hex(c)
            fg = hud_fg(c)
            win.configure(bg=bg)
            hud.configure(bg=bg, fg=fg)
            hud_var.set(
                f"{win_label}  ·  RGB {c[0]}, {c[1]}, {c[2]}\n"
                "F/F11: fullscreen   Space/Click: hide label   W/1-5/R/G/B: patch   N: new window   Esc/Q: close"
            )
            if state["hud"]:
                hud.place(relx=0.02, rely=0.96, anchor="sw")
            else:
                hud.place_forget()

        def toggle_fullscreen(_event=None) -> None:
            state["fs"] = not state["fs"]
            win.attributes("-fullscreen", state["fs"])

        def toggle_hud(_event=None) -> None:
            state["hud"] = not state["hud"]
            refresh()

        def close_win(_event=None) -> None:
            if win in open_windows:
                open_windows.remove(win)
            win.destroy()
            if not open_windows:
                root.quit()

        def on_key(event) -> None:
            k = (event.keysym or "").lower()
            if k in ("f", "f11"):
                toggle_fullscreen()
            elif k == "space":
                toggle_hud()
            elif k in ("escape", "q"):
                close_win()
            elif k == "n":
                spawn_window(f"PATCH {len(open_windows) + 1}", len(open_windows))
            elif k in PRESETS:
                state["rgb"] = PRESETS[k][1]
                refresh()

        win.bind("<Key>", on_key)
        win.bind("<Button-1>", toggle_hud)
        win.protocol("WM_DELETE_WINDOW", close_win)
        open_windows.append(win)
        refresh()
        if fullscreen:
            win.attributes("-fullscreen", True)

    if windows == 2 and label == "WHITE PATCH":
        spawn_window("REFERENCE", 0)
        spawn_window("TARGET", 1)
    else:
        for idx in range(windows):
            win_label = label if windows == 1 else f"{label} {idx + 1}"
            spawn_window(win_label, idx)

    root.mainloop()
    return 0


def run_selftest() -> int:
    assert parse_rgb("255,255,255") == (255, 255, 255)
    assert parse_rgb("128, 64, 0") == (128, 64, 0)
    assert rgb_hex((255, 16, 0)) == "#ff1000"
    page = render_html((255, 255, 255), "REFERENCE")
    assert "REFERENCE" in page and "#ffffff" in page

    server = HTTPServer(("127.0.0.1", 0), make_handler((255, 255, 255), "WHITE"))
    port = server.server_port
    thread = threading.Thread(target=server.handle_request, daemon=True)
    thread.start()
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/reference?rgb=255,255,255", timeout=5) as resp:
            body = resp.read().decode("utf-8")
            assert resp.status == 200
            assert "REFERENCE" in body
    finally:
        thread.join(timeout=5)
        server.server_close()

    print("ok   tae-screen selftest passed")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="tae-screen",
        description="Display solid white/gray/RGB calibration patches on one or two screens.",
    )
    parser.add_argument("--rgb", default="255,255,255", help="Initial patch color as r,g,b (0..255, default 255,255,255).")
    parser.add_argument("--gray", type=int, default=None, help="Shortcut for neutral gray level 0..255.")
    parser.add_argument("--label", default="WHITE PATCH", help="Corner label shown until hidden.")
    parser.add_argument("--windows", type=int, default=1, help="Number of desktop patch windows to open (default 1).")
    parser.add_argument("--dual", action="store_true", help="Open two desktop windows (REFERENCE and TARGET) for Case 2.")
    parser.add_argument("--fullscreen", action="store_true", help="Start desktop window(s) in fullscreen.")
    parser.add_argument("--hide-hud", action="store_true", help="Hide the corner instruction HUD immediately.")
    parser.add_argument("--serve", action="store_true", help="Serve an HTML5 fullscreen patch page over HTTP for any device.")
    parser.add_argument("--host", default="0.0.0.0", help="Bind host for --serve (default 0.0.0.0).")
    parser.add_argument("--port", type=int, default=8767, help="Bind port for --serve (default 8767).")
    parser.add_argument("--selftest", action="store_true", help="Run built-in self-test and exit.")
    args = parser.parse_args(argv)

    if args.selftest:
        return run_selftest()

    if args.gray is not None:
        if not 0 <= args.gray <= 255:
            parser.error("--gray must be in 0..255")
        rgb = (args.gray, args.gray, args.gray)
    else:
        try:
            rgb = parse_rgb(args.rgb)
        except ValueError as exc:
            parser.error(str(exc))

    if args.serve:
        if not 1 <= args.port <= 65535:
            parser.error("--port must be in 1..65535")
        return run_server(args.host, args.port, rgb, args.label)

    windows = 2 if args.dual else args.windows
    if windows < 1 or windows > 8:
        parser.error("--windows must be in 1..8")
    return run_gui(rgb, args.label, windows, args.fullscreen, args.hide_hud)


if __name__ == "__main__":
    raise SystemExit(main())
