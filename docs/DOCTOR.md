# Check your setup before creating an app

Run the [offline check](../tools/doctor.py) from a source checkout or the extracted full SDK ZIP with Python 3.9+. Pick only the languages you intend to use. The Zig-only archive has its own [quick start](../starter/README.md) and needs no Python.

```sh
python3 tools/doctor.py zig
python3 tools/doctor.py rust go --template jobs
python3 tools/doctor.py --json
```

The Zig check covers the source framework with Zig 0.14.1.
Users of Zig 0.17.1 on Linux x64, Linux ARM64 and macOS ARM64 can [link the separate adapter](../bindings/zig17/README.md)
against a prebuilt SDK. The adapter has a smaller API.

Without language arguments the check covers all three. Choose `--template projects` (default) to search a review queue, `--template jobs` to browse 100,000 rows, `--template compose` for a multiline draft, or `--template counter` for the smallest example. The tool prints commands to create and test the selected app. Run each sequence from the SDK root. Pick a fresh directory name if the suggested one exists.

| Result | What to do |
| --- | --- |
| `ready` | Follow the printed commands to generate the app and run its headless tests. |
| `build` | Run the printed Zig command once to build the native archive, then generate the app. Rust and Go can share that build. |
| `blocked` | Fix the reported prerequisite and repeat the check. Other languages have independent results. |

For CI, `--json` returns `host` and a `checks` object keyed by language. Each entry contains `status`, `details` and `commands`. Exit code 0 means every requested path is ready or buildable, 1 means at least one is blocked, and 2 means invalid arguments. Require `status == "ready"` if your job expects prebuilt archives. Reports can contain local paths.

## What the check covers

- Zig must be on PATH at the version in `build.zig.zon`. The Rust and Go minimum versions come from their package manifests. With a matching prebuilt SDK, neither native starter needs Zig.
- Rust and Go static starters target Linux x64, Linux arm64 and macOS arm64. The check probes the selected compiler, linker and target. Go needs cgo enabled. For Windows Rust shared linking see the [Rust guide](../bindings/rust/README.md).
- The check looks for the generator helpers, binding sources, license, notices and selected template. If a file is missing, restore it from the same SDK version. The [existing app generator](INSTALL-NATIVE.md#add-tidal-to-an-existing-cli) uses the same binding file list and checks it before creating a dependency directory. It does not need a starter template.
- The generator prefers `dist/<host>` and falls back to `zig-out`. The check compares headers and looks for a native Tidal symbol and a matching object format inside the archive. If you want a specific local build, pass `--prefix zig-out` to [the generator](INSTALL-NATIVE.md).
- Rust’s `TIDAL_LIB_DIR` can override even the archive in a newly generated app. Unset it before building to keep the app portable. If set, the check expects an absolute directory containing the host’s static archive.

The script reads SDK files and queries installed tools for versions and configuration. It does not install dependencies, create projects, compile, link or open a terminal. Custom compiler wrappers and toolchain managers on PATH control their own behavior. Use [the release checks](COMPATIBILITY.md) for complete file verification and run the generated tests to confirm linking.
