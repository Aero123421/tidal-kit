"""Check that archives in the SDK contain the same code and libraries as the SDK."""
import argparse
from hashlib import sha256
import json
import math
from pathlib import Path
import re
import sys
import tarfile
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
sys.path.insert(0, str(ROOT / "tools"))
from compat_wheel import check_wheel_sources
from versions import check
from verify import APPS, POSIX_TARGETS

DIST = ROOT / "dist"


def require_bytes(data, expected):
    if data != expected.read_bytes():
        raise ValueError(f"Bundle disagrees with {expected.relative_to(ROOT)}")


def sources(path, prefix, base, required, overrides=None, *, executables=()):
    names = set()
    with tarfile.open(path, mode="r:gz") as tar:
        for member in tar:
            name = Path(member.name).relative_to(prefix)
            if not member.isfile() or ".." in name.parts or name in names:
                raise ValueError(f"Unexpected archive member {member.name}")
            expected_mode = 0o755 if name.as_posix() in executables else 0o644
            if member.mode != expected_mode or member.mtime != 0:
                raise ValueError(f"Unexpected file mode or timestamp for {member.name}")
            names.add(name)
            source = (overrides or {}).get(name, base / name)
            with tar.extractfile(member) as data:
                require_bytes(data.read(), source)
    missing = set(map(Path, required)) - names
    if missing:
        raise ValueError(f"{path.name} missing {missing}")
    print(f"PASS {path.name} matches {len(names)} source files")


def launchers():
    expected = {"review" if name == "tidal-review" else name for name in APPS}
    sh = (ROOT / "demo.sh").read_text(encoding="utf-8")
    ps = (ROOT / "demo.ps1").read_text(encoding="utf-8")
    shell = re.search(r"^apps='([^']+)'", sh, re.MULTILINE)
    powershell = re.search(r"\[ValidateSet\((.*?)\)\]", ps)
    if not shell or set(shell[1].split()) != expected:
        raise ValueError("demo.sh commands differ from the SDK apps")
    if not powershell or set(json.loads("[" + powershell[1] + "]")) != expected | {"help"}:
        raise ValueError("demo.ps1 commands differ from the SDK apps")
    print(f"PASS both demo launchers list all {len(expected)} SDK apps")


def bundles(version):
    launchers()
    zig = f"tidal-{version}"
    sources(DIST / "zig" / f"{zig}.tar.gz", zig, ROOT,
            ["build.zig", "build.zig.zon", "src/root.zig", "tools/new.zig", "skills/tidal-kit/SKILL.md",
             "src/fonts/ui-400.bin", "src/fonts/ui-600.bin",
             "src/fonts/mono-400.bin", "src/fonts/mono-700.bin",
             "src/fonts/LICENSE-Inter.txt", "LICENSE", "NOTICE"],
            {Path("README.md"): ROOT / "starter/README.md"})
    for binding in ("js", "react", "solid"):
        base = ROOT / "bindings" / binding
        package = json.loads((base / "package.json").read_bytes())["name"]
        required = ["package.json", "LICENSE", "index.js", "index.d.ts"]
        if binding == "js":
            required += ["NOTICE", "LICENSE-Inter.txt", "cli.js", "tidal.wasm", "pixel.wasm", "canvas.js", "canvas.d.ts"]
        sources(DIST / "npm" / f"{package}-{version}.tgz", "package", base, required,
                executables=("cli.js",) if binding == "js" else ())

    sources(DIST / "npm" / f"create-tidal-kit-{version}.tgz", "package", ROOT / "bindings/create-tidal-kit",
            ["package.json", "LICENSE", "index.js", "README.md"], executables=("index.js",))
    for target, tag, library in (
        ("linux-x64", "linux_x86_64", "lib/libtidal.so"),
        ("linux-arm64", "linux_aarch64", "lib/libtidal.so"),
        ("macos-arm64", "macosx_*_arm64", "lib/libtidal.dylib"),
        ("windows-x64", "win_amd64", "bin/tidal.dll"),
    ):
        wheel, = (DIST / "wheels").glob(f"tidal_kit-{version}-py3-none-{tag}.whl")
        with ZipFile(wheel) as archive:
            check_wheel_sources(archive)
            require_bytes(archive.read("tidal/" + Path(library).name), DIST / target / library)
            pixels = library.replace("tidal.", "tidal_pixels.")
            require_bytes(archive.read("tidal/" + Path(pixels).name), DIST / target / pixels)
        print(f"PASS {wheel.name} matches the Python wrapper, examples, quick start, libraries and licenses")

    with ZipFile(DIST / "skills/tidal-kit.zip") as archive:
        for name in ("skills/tidal-kit/SKILL.md", "LICENSE", "NOTICE"):
            require_bytes(archive.read("tidal-kit/" + Path(name).name), ROOT / name)
    print("PASS standalone skill matches the SDK")


def startup(report):
    runner = ROOT / "bench/launch.py"
    if (report["runnerSha256"] != sha256(runner.read_bytes()).hexdigest()
            or set(report["apps"]) != {"jobs", "projects", "compose", "plot", "inspect", "studio"}
            or (report["width"], report["height"], report["rounds"]) != (96, 24, 60)
            or report["columns"] != ["launchNs", "rssKiB"]):
        raise ValueError("Launch measurement inputs changed")
    count = report["rounds"]
    for name, case in report["apps"].items():
        binary = (DIST / "linux-x64/bin" / name).read_bytes()
        if (case["sha256"] != sha256(binary).hexdigest() or len(binary) != case["bytes"]
                or case["frameBytes"] <= 0 or not re.fullmatch("[a-f0-9]{64}", case["frameSha256"])
                or len(case["trials"]) != count
                or any(ns <= 0 or rss <= 0 for ns, rss in case["trials"])):
            raise ValueError(f"Invalid launch evidence for {name}")
        times, memory = map(sorted, zip(*case["trials"]))
        middle = math.ceil(count / 2) - 1
        if (round(times[middle] / 1e6, 3) != case["p50ms"]
                or round(times[math.ceil(count * .95) - 1] / 1e6, 3) != case["p95ms"]
                or memory[middle] != case["p50rssKiB"]):
            raise ValueError(f"Launch percentiles disagree with the trials for {name}")
    print("PASS six launch binaries and all 360 measured starts")


def editing(report, seconds, rate, *, packaged):
    paths = [ROOT / "bench/interactive.py"]
    if packaged:
        paths.extend([ROOT / "bindings/python/tidal.py", DIST / "linux-x64/lib/libtidal.so"])
    if any(report["sha256"][p.name] != sha256(p.read_bytes()).hexdigest() for p in paths):
        raise ValueError("Interactive benchmark inputs changed")
    samples = report["samples"]
    latency = report["twoRoundTripsMs"]
    if (report["requestedSeconds"] != seconds or report["targetCyclesPerSecond"] != rate
            or report["elapsedSeconds"] < seconds or not report["terminalRestored"]
            or report["resizes"] != (report["cycles"] - 1) // 20
            or report["outputBytes"] <= 0 or len(samples) < seconds // 300
            or samples[-1]["cycles"] != report["cycles"]
            or samples[-1]["seconds"] != report["elapsedSeconds"]
            or len({s["fds"] for s in samples}) != 1 or any(s["rss"] <= 0 for s in samples)
            or any(a["cycles"] > b["cycles"] or a["seconds"] > b["seconds"]
                   for a, b in zip(samples, samples[1:]))
            or not 0 <= latency["p50"] <= latency["p95"] <= latency["p99"] <= latency["maximum"]):
        raise ValueError("Incomplete interactive benchmark")
    print(f"PASS {seconds}s of interaction at a target of {rate} cycles per second")


def last_counters(lines, pattern):
    previous = ()
    for line in lines:
        match = re.fullmatch(pattern, line)
        if not match:
            raise ValueError(f"Malformed endurance sample: {line}")
        current = tuple(float(x) if "." in x else int(x) for x in match.groups())
        if any(a > b for a, b in zip(previous, current)):
            raise ValueError(f"Endurance counters moved backwards at {line}")
        previous = current
    return previous


def endurance_inputs(root):
    """Return a sha256sum-compatible list for the packaged endurance workloads."""
    paths = {
        "bench/session.mjs", "bench/soak.zig", "tests/platform_images.py",
        "dist/linux-x64/bin/studio", "bindings/js/package.json",
        "examples/review/desktop.png", "examples/review/mobile.png",
    }
    for pattern in ("src/**/*.zig", "src/**/*.bin", "bindings/js/*.wasm", "bindings/js/*.js"):
        paths.update(p.relative_to(root).as_posix() for p in root.glob(pattern)
                     if not p.name.endswith(".test.js"))
    return "".join(f"{sha256((root / p).read_bytes()).hexdigest()}  {p}\n" for p in sorted(paths))


def endurance(reports, version, seconds, *, suffix=""):
    """Reject a smoke test, a truncated log or a cache limit violation."""
    cells = (reports / f"soak{suffix}-{version}.txt").read_text(encoding="utf-8").splitlines()
    if len(cells) < seconds // 120 or cells[-1] != f"PASS requested_seconds={seconds}":
        raise ValueError("Missing grid soak samples or completion marker")
    elapsed, frames, written, epochs, peak = last_counters(
        cells[:-1], r"elapsed_ms=(\d+) frames=(\d+) bytes=(\d+) epochs=(\d+) peak_arena=(\d+)")
    if elapsed < seconds * 1000 or not 0 < epochs <= frames <= written or not 0 < peak <= 768 * 1024:
        raise ValueError("Invalid grid soak totals")
    if not (epochs - 1) * 1024 <= frames <= epochs * 1024:
        raise ValueError("Frame count disagrees with the number of grid batches")
    images = (reports / f"images-pty{suffix}-{version}.txt").read_text(encoding="utf-8").splitlines()
    if len(images) < seconds // 120 or not re.fullmatch(r"scaled_frames=[1-9]\d*", images[-2]):
        raise ValueError("Incomplete image output or missing scale change")
    counters = r"(\d+\.\d+)s frames=(\d+) tiles=(\d+) zlib=(\d+) wire_bytes=(\d+) resizes=(\d+)"
    prior = last_counters(images[:-2], "elapsed=" + counters)
    final = last_counters(images[-1:], "PASS " + counters + r" removed=(\d+)")
    if final[0] < seconds or min(final[1:]) <= 0 or any(a > b for a, b in zip(prior, final)):
        raise ValueError("Invalid image test totals")
    session = json.loads((reports / f"session{suffix}-{version}.json").read_bytes())
    setup, run = session["setup"], session["run"]
    transcript, deck, traffic = session["transcript"], session["imageDeck"], session["traffic"]
    work = session["workMs"]
    if (session["version"] != version or setup["requestedSeconds"] != seconds or run["seconds"] < seconds
            or run["frames"] <= 0 or run["frames"] != work["all"]["count"]
            or not 0 < transcript["peakBytes"] <= setup["transcriptLimits"]["maxBytes"]
            or not 0 < transcript["peakEntries"] <= setup["transcriptLimits"]["maxEntries"]
            or not 0 < deck["peakCachedBytes"] <= setup["imageLimits"]["maxBytes"]
            or deck["cachedBytesAfterDestroy"] or not traffic["stableFrames"] or traffic["stableImageBytes"]):
        raise ValueError("Incomplete session replay or cache limits exceeded")
    # The replay loads one PNG per cycle. The other frames either zoom or
    # change only the text. Match the three groups to the timing samples.
    if (setup["targetFps"] != 30 or setup["imageCycleFrames"] != 32
            or deck["decoded"] != (run["frames"] + 31) // 32
            or work["png"]["count"] != deck["decoded"]
            or work["text"]["count"] != traffic["stableFrames"]
            or deck["decoded"] + run["zooms"] + traffic["stableFrames"] != run["frames"]
            or not 0 < deck["bytes"] == traffic["imageBytes"]
            or not 0 < deck["sent"] == traffic["uploadedTiles"]):
        raise ValueError("Session workload disagrees with the timing or transfer counts")
    samples = session["memory"]["samples"]
    if (len(samples) != 12 or samples[-1]["frames"] != run["frames"]
            or samples[-1]["seconds"] < seconds
            or any(s["rss"] <= 0 or s["transcriptBytes"] > transcript["peakBytes"]
                   or s["cachedImageBytes"] > deck["peakCachedBytes"] for s in samples)
            or any(a["frames"] >= b["frames"] or a["seconds"] >= b["seconds"]
                   for a, b in zip(samples, samples[1:]))):
        raise ValueError("Incomplete or inconsistent session memory samples")
    print(f"PASS {seconds}s each of grid rendering, image output and session replay")


def evidence(version):
    # A locally rebuilt SDK may have valid binaries with different hashes.
    # Only request this comparison for the exact build under review.
    reports = ROOT / "reports"
    startup(json.loads((reports / f"launch-{version}.json").read_bytes()))
    # The twelve-hour run predates the packaged binding. Its driver is unchanged.
    editing(json.loads((reports / f"interactive-{version}.json").read_bytes()), 43200, 4, packaged=False)
    editing(json.loads((reports / f"interactive-target25-{version}.json").read_bytes()), 7200, 25, packaged=False)
    editing(json.loads((reports / f"interactive-target50-{version}.json").read_bytes()), 7200, 50, packaged=True)
    baseline = (ROOT / "tests/compat.c").read_text(encoding="utf-8")
    abi_symbols = len(re.findall(r"^(?:NATIVE_)?API\(tidal_\w+,", baseline, re.M))
    targets = {*POSIX_TARGETS, "windows-x64"}
    for name, expected in (("c-client-links", targets), ("c-client-linux", {"linux-x64"})):
        report = json.loads((reports / f"{name}-{version}.json").read_bytes())
        checks = report["checks"]
        if len(checks) != len(expected) or {c["target"] for c in checks} != expected:
            raise ValueError(f"Incomplete target list in {name}")
        for item in checks:
            target = item["target"]
            clients = {"abi", "grid", "pixels"}
            paths = {"include/tidal.h", "include/tidal_app.h", "include/tidal_pixels.h"}
            if target == "windows-x64":
                clients.add("direct")
                paths.update({"bin/tidal.dll", "bin/tidal_pixels.dll", "lib/tidal.lib", "lib/tidal_pixels.lib"})
            else:
                ext = "dylib" if target.startswith("macos") else "so"
                paths.update({f"lib/libtidal.{ext}", f"lib/libtidal_pixels.{ext}"})
            if (set(item["linked"]) != clients or set(item["sha256"]) != paths
                    or item["abi_symbols"] != abi_symbols
                    or (name == "c-client-linux" and item["execution"] != "native")):
                raise ValueError(f"Incomplete {target} client checks in {name}")
            for path, digest in item["sha256"].items():
                file = DIST / target / path
                if sha256(file.read_bytes()).hexdigest() != digest:
                    raise ValueError(f"{name} differs at {file}")
    comparison = json.loads((reports / f"comparison-{version}.json").read_bytes())
    inputs = {"js": "bindings/js/index.js", "wasm": "bindings/js/tidal.wasm",
              "lock": "bench/compare/package-lock.json", "runner": "bench/compare/run.mjs",
              "trial": "bench/compare/trial.mjs", "fixture": "bench/compare/fixture.mjs"}
    for key, path in inputs.items():
        if sha256((ROOT / path).read_bytes()).hexdigest() != comparison["sha256"][key]:
            raise ValueError(f"Benchmark input differs at {path}")
    captures = json.loads((reports / f"captures-{version}.json").read_bytes())
    sources = {"bench/captures.mjs"} | {
        f"bindings/js/{name}" for name in ("attachments.js", "captures.js", "image-worker.js", "image-cells.js", "pixels.js", "abi.js",
                                          "index.js", "tidal.wasm", "pixel.wasm")}
    if captures["sha256"] != {path: sha256((ROOT / path).read_bytes()).hexdigest() for path in sources}:
        raise ValueError("Capture benchmark input files changed")
    fixtures = captures["fixtures"]
    if [f["name"] for f in fixtures] != ["desktop", "mobile"] or len({f["ansi"] for f in fixtures}) != 2:
        raise ValueError("Expected two distinct capture frames")
    for fixture in fixtures:
        path = ROOT / "examples" / "review" / (fixture["name"] + ".png")
        if sha256(path.read_bytes()).hexdigest() != fixture["sha256"] or path.stat().st_size != fixture["length"]:
            raise ValueError(f"Capture fixture changed at {path}")
    plain, pinned = captures["unpinned"], captures["pinned"]
    count = captures["rounds"]
    limit = captures["options"]["maxEntries"]
    if (captures["version"] != version or count <= 0 or pinned["decoded"] != len(fixtures)
            or plain["decoded"] != count + len(fixtures) or pinned["reused"] != count
            or plain["reused"] != 0 or plain["cachedBytes"] != pinned["cachedBytes"]
            or not 0 < plain["cachedBytes"] <= captures["options"]["maxBytes"]
            or any(run["entries"] != limit or run["evictions"] != count + len(fixtures) - limit
                   for run in (plain, pinned))):
        raise ValueError("Unexpected capture cache accounting")
    print("PASS capture fixtures, benchmark inputs and cache accounting")
    live = json.loads((reports / f"session-typing-{version}.json").read_bytes())
    inputs = ["bench/session_typing.py", "tests/session_view.py", "bindings/js/cli.js",
              "bindings/js/session-starter.js", "bindings/js/app.js", "bindings/js/tty-output.js",
              "bindings/js/attachments.js", "bindings/js/session.js", "bindings/js/sources.js", "bindings/js/tidal.wasm",
              "bindings/js/image-worker.js", "bindings/js/image-cells.js", "bindings/js/pixels.js",
              "bindings/js/image-panes.js", "bindings/js/fit-kitty.js", "bindings/js/index.js", "bindings/js/abi.js",
              "bindings/js/pixel.wasm", "examples/review/desktop.png", "examples/review/mobile.png"]
    if live["sha256"] != {path: sha256((ROOT / path).read_bytes()).hexdigest() for path in inputs}:
        raise ValueError("Session typing inputs differ from the recorded build")
    cases = [("default", 30), ("default", 120), ("480x360", 30), ("480x360", 120)]
    order = [(i + 1, *case) for i in range(len(cases)) for case in cases[i:] + cases[:i]]
    if (live["version"] != version or (live["columns"], live["rows"]) != (120, 32)
            or [(r["round"], r["previewMax"], r["maxFps"]) for r in live["trials"]] != order
            or any(r["keys"] != 96 or r["replacements"] != 12 or not r["ptyBytes"]
                   or not 0 <= r["p50ms"] <= r["p95ms"] <= r["maxms"] for r in live["trials"])):
        raise ValueError("Incomplete live typing trials")
    print("PASS live session typing inputs and all sixteen trials")
    typing = json.loads((reports / f"typing-{version}.json").read_bytes())
    if sha256((DIST / "linux-x64/bin/compose").read_bytes()).hexdigest() != typing["sha256"]["zig"]:
        raise ValueError("The packaged Compose executable differs from the typing benchmark")
    print("PASS C client, JS benchmark and Compose input hashes")
    # A redirected command can exit successfully with an empty output file.
    # Keep completeness checks separate from machine-specific timings.
    for name, markers in (
        ("bench", ("idle", "one_cell", "redraw_same", "change_all", "waves")),
        ("bench-data", ("table", "tree", "tree setup")),
    ):
        data = (reports / f"{name}-{version}.txt").read_text(encoding="utf-8")
        if any(not any(line.startswith(marker) for line in data.splitlines()) for marker in markers):
            raise ValueError(f"Incomplete benchmark output for {name}")
    if endurance_inputs(ROOT) != (reports / f"endurance-{version}.sha256").read_text(encoding="utf-8"):
        raise ValueError("Endurance inputs differ from the recorded run")
    endurance(reports, version, 3600)
    endurance(reports, version, 18000, suffix="-5h")
    if (len(comparison["trials"]) != 2 * comparison["settings"]["pairs"]
            or not comparison["trials"]
            or any(set(typing["latencyUs"][lang]) != {"short", "many_lines", "single_line"}
                   for lang in ("zig", "rust", "go"))):
        raise ValueError("Incomplete comparison or typing results")
    print("PASS recorded workloads, paired trials and typing cases")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--reports", action="store_true", help="compare this exact build to the published measurements")
    mode.add_argument("--endurance-inputs", action="store_true",
                      help="print hashes before running Linux x86-64 grid, image and session workloads")
    args = parser.parse_args()
    if args.endurance_inputs:
        sys.stdout.write(endurance_inputs(ROOT))
        sys.exit(0)
    version = check()
    bundles(version)
    if args.reports:
        evidence(version)
