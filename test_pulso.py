import os, tempfile
from pathlib import Path

os.environ["PULSO_APO_DIR"] = tmp = tempfile.mkdtemp()
import pulso  # noqa: E402

pulso.STATE_FILE = Path(tmp) / "estado.json"

s = pulso.clean({"bands": [30, -99, "x", 3], "width": 9, "gain": float("nan"), "custom": {"Mio": {"bass": 50}}})
assert s["bands"][:4] == [12, -12, 0, 3] and len(s["bands"]) == 10, s["bands"]
assert s["width"] == 2 and s["gain"] == 0 and s["custom"]["Mio"]["bass"] == 12

s.update(peak=4, antiClip=True, gain=1, bass=6, width=1.5)
cfg = pulso.apo_config(s)
assert "Preamp: -3.00 dB" in cfg and "LSC Fc 105 Hz Gain 6.00" in cfg and "PK Fc 31 Hz Gain 12.00" in cfg, cfg
assert "Copy: L=1.250*L+-0.250*R R=1.250*R+-0.250*L" in cfg, cfg
assert "Preamp" not in pulso.apo_config({**s, "on": False})

(Path(tmp) / "config.txt").write_text("Preamp: -6 dB\nInclude: example.txt\n")
assert pulso.apply(s)["ok"]
assert (Path(tmp) / "config.txt").read_text().strip() == "Include: pulso.txt"
assert "example.txt" in (Path(tmp) / "config.antes-de-pulso.txt").read_text()
assert (Path(tmp) / "pulso.txt").read_text() == cfg
print("OK")
