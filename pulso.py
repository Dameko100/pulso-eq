"""Pulso EQ: ecualizador para TODO el sonido de Windows.

El motor es Equalizer APO (vive dentro del audio de Windows). Esta app es el panel:
guarda tus ajustes y escribe el archivo que Equalizer APO lee al instante.
"""
import json
import math
import os
import subprocess
import sys
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
APO_DIR = Path(os.environ.get("PULSO_APO_DIR", r"C:\Program Files\EqualizerAPO\config"))
STATE_FILE = HERE / "estado.json"
OUR_FILE = "pulso.txt"
FREQS = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
PORT = 47123
DEFAULT = {"on": True, "bands": [0.0] * 10, "bass": 0.0, "treble": 0.0, "width": 1.0,
           "gain": 0.0, "antiClip": True, "peak": 0.0, "preset": "Plano", "custom": {}}


def num(v, lo, hi, d=0.0):
    try:
        v = float(v)
    except (TypeError, ValueError):
        return d
    return round(min(hi, max(lo, v)), 2) if math.isfinite(v) else d


def sound(s):
    bands = (list(s.get("bands") or []) + [0] * 10)[:10]
    return {"bands": [num(b, -12, 12) for b in bands], "bass": num(s.get("bass"), -12, 12),
            "treble": num(s.get("treble"), -12, 12), "width": num(s.get("width"), 0, 2, 1.0)}


def clean(s):
    if not isinstance(s, dict):
        raise ValueError("estado invalido")
    custom = s.get("custom") if isinstance(s.get("custom"), dict) else {}
    return {"on": bool(s.get("on", True)), **sound(s), "gain": num(s.get("gain"), -12, 12),
            "antiClip": bool(s.get("antiClip", True)), "peak": num(s.get("peak"), 0, 40),
            "preset": str(s.get("preset", ""))[:40],
            "custom": {str(k)[:40]: sound(v) for k, v in list(custom.items())[:50] if isinstance(v, dict)}}


def apo_config(s):
    """Traduce el estado al idioma de Equalizer APO."""
    out = ["# Pulso EQ: archivo generado automaticamente, no editar a mano"]
    if not s["on"]:
        return out[0] + "\n"
    out.append(f"Preamp: {s['gain'] - (s['peak'] if s['antiClip'] else 0):.2f} dB")
    if s["bass"]:
        out.append(f"Filter: ON LSC Fc 105 Hz Gain {s['bass']:.2f} dB Q 0.71")
    out += [f"Filter: ON PK Fc {f} Hz Gain {g:.2f} dB Q 1.41" for f, g in zip(FREQS, s["bands"]) if g]
    if s["treble"]:
        out.append(f"Filter: ON HSC Fc 6000 Hz Gain {s['treble']:.2f} dB Q 0.71")
    if s["width"] != 1:  # Espacio 3D: mid/side. 0 = mono, 1 = normal, 2 = muy abierto
        a, b = (1 + s["width"]) / 2, (1 - s["width"]) / 2
        out.append(f"Copy: L={a:.3f}*L+{b:.3f}*R R={a:.3f}*R+{b:.3f}*L")
    return "\n".join(out) + "\n"


def write(path, text):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(text, encoding="utf-8")
    os.replace(tmp, path)


def load():
    try:
        return clean(json.loads(STATE_FILE.read_text(encoding="utf-8")))
    except (OSError, ValueError):
        return clean(DEFAULT)


def apply(s):
    """Guarda el estado y lo manda a Equalizer APO. Devuelve el estado del motor."""
    write(STATE_FILE, json.dumps(s, ensure_ascii=False, indent=1))
    if not APO_DIR.exists():
        return {"installed": False, "ok": False, "error": "Equalizer APO no esta instalado"}
    try:
        cfg, line = APO_DIR / "config.txt", f"Include: {OUR_FILE}"
        old = cfg.read_text(encoding="utf-8", errors="replace") if cfg.exists() else ""
        if line not in old:  # primera vez: copia de seguridad y conectamos nuestro archivo
            backup = APO_DIR / "config.antes-de-pulso.txt"
            if old and not backup.exists():
                write(backup, old)
            write(cfg, line + "\n")
        write(APO_DIR / OUR_FILE, apo_config(s))
        return {"installed": True, "ok": True, "error": ""}
    except PermissionError:
        return {"installed": True, "ok": False, "error": "Sin permiso para escribir en la carpeta de Equalizer APO: abre Pulso como administrador"}
    except OSError as e:
        return {"installed": True, "ok": False, "error": str(e)}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def local(self):  # solo esta PC, y solo nuestra pagina (evita que una web ajena toque tu audio)
        ok = {f"127.0.0.1:{PORT}", f"localhost:{PORT}"}
        origin = self.headers.get("Origin")
        return self.headers.get("Host") in ok and (origin is None or origin.split("//")[-1] in ok)

    def do_GET(self):
        if not self.local():
            return self.reply(403, {"error": "prohibido"})
        if self.path == "/":
            return self.reply(200, (HERE / "index.html").read_bytes(), "text/html; charset=utf-8")
        if self.path == "/api/state":
            s = load()
            return self.reply(200, {"state": s, "apo": apply(s)})
        self.reply(404, {"error": "no existe"})

    def do_POST(self):
        if not self.local() or self.headers.get("Content-Type") != "application/json":
            return self.reply(403, {"error": "prohibido"})
        if self.path != "/api/state":
            return self.reply(404, {"error": "no existe"})
        n = int(self.headers.get("Content-Length") or 0)
        if n > 200_000:
            return self.reply(413, {"error": "demasiado grande"})
        try:
            s = clean(json.loads(self.rfile.read(n)))
        except ValueError:
            return self.reply(400, {"error": "estado invalido"})
        self.reply(200, {"apo": apply(s)})


def open_window(url):
    if os.name == "nt":  # ventana propia sin barra de navegador (modo app de Edge)
        subprocess.Popen(["cmd", "/c", "start", "", "msedge", f"--app={url}", "--window-size=1180,860"])
    else:
        webbrowser.open(url)


def main():
    url = f"http://127.0.0.1:{PORT}/"
    try:
        server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    except OSError:  # ya estaba abierto: solo mostramos la ventana
        return open_window(url)
    apply(load())
    print("Pulso EQ encendido en", url)
    print("Cierra esta consola para apagar el panel (tu ecualizacion SIGUE activa en Windows).")
    if "--no-window" not in sys.argv:
        open_window(url)
    server.serve_forever()


if __name__ == "__main__":
    main()
