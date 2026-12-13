"""Build an offline Go project against only the extracted SDK and target library."""
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import platform
import shutil
import subprocess

root = Path(__file__).resolve().parents[1]
target, envkey, filename = {
    ("Linux", "x86_64"): ("linux-x64", "LD_LIBRARY_PATH", "libtidal.so"),
    ("Linux", "aarch64"): ("linux-arm64", "LD_LIBRARY_PATH", "libtidal.so"),
    ("Darwin", "arm64"): ("macos-arm64", "DYLD_LIBRARY_PATH", "libtidal.dylib"),
}[(platform.system(), platform.machine())]

with TemporaryDirectory(prefix="tidal go client ") as folder:
    sdk = Path(folder) / "sdk"
    lib = Path("dist") / target / "lib" / filename
    sources = [p.relative_to(root) for p in (root / "bindings/go").glob("*.go")]
    for name in (lib, Path("bindings/go/go.mod"), Path("include/tidal.h"), *sources):
        (sdk / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(root / name, sdk / name)
    app = sdk.parent / "app"
    app.mkdir()
    (app / "go.mod").write_text("""module example.invalid/app

go 1.20

require github.com/Aero123421/tidal-kit/bindings/go/v2 v2.0.0
replace github.com/Aero123421/tidal-kit/bindings/go/v2 => ../sdk/bindings/go
""", encoding="utf-8")
    (app / "main.go").write_text('''package main
import (
    "fmt"
    ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)
func main() {
    screen, err := ui.New(6, 1)
    if err != nil { panic(err) }
    defer screen.Close()
    if _, err := screen.Text(1, 0, "海", ui.Style{}); err != nil { panic(err) }
    snapshot, err := screen.Snapshot()
    if err != nil { panic(err) }
    fmt.Print(snapshot)
}
''', encoding="utf-8")
    env = dict(os.environ, CGO_ENABLED="1", GOTOOLCHAIN="local", GOPROXY="off", GOWORK="off")
    env[envkey] = str((sdk / lib).parent)
    for key in ("CGO_LDFLAGS", "CGO_CFLAGS", "LIBRARY_PATH"):
        env.pop(key, None)
    subprocess.run(["go", "build", "-o", "app", "."], cwd=app, env=env, check=True, timeout=180)
    data = subprocess.check_output([app / "app"], env=env, cwd=app, timeout=15)
    if data != " 海   ".encode():
        raise ValueError(data)
    print("PASS", target, "Go consumer without zig-out")
