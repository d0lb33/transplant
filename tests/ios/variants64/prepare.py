"""Prepare a new private test port from make.sh's two folders."""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tools"))
import port_setup

where = Path(sys.argv[1]).resolve()
port = where / "port"
port_setup.save(port, dict(folder=str(where / "Game"), exe="probe64.exe", bits=64, title="VariantOwn" if (where / "Overlay/steam_api64.dll").exists() else "VariantFixture",
                           files=[], steam="none", steam_app_id=0, launch="", touch="xinput", menu_escape=False,
                           game_files="inside", prepared_shaders=False))


def change(op, value, path=""):
    return port_setup.variant(port, dict(op=op, value=value, path=path))


change("new", "Fixture")
change("import", str(where / "Overlay"))
change("exe", "alternate.exe")
change("steam", "game" if (where / "Overlay/steam_api64.dll").exists() else "off")
for dll in ["One/plugin.dll", "Two/plugin.dll", "broken.dll", "version.dll"]:
    state = change("provider", "guest", dll)
if state["problem"]:
    sys.exit(state["problem"])
assert "normaliz.dll" in state["plan"]["host"]
print(state["plan"])
