# Check your setup before creating an app

Run the [offline check](../tools/doctor.py) from a source checkout or the extracted full SDK ZIP with Python 3.9+. Pick only the languages you intend to use. The Zig-only archive has its own [quick start](../starter/README.md) and needs no Python.

```sh
python3 tools/doctor.py zig
python3 tools/doctor.py rust go --template jobs
python3 tools/doctor.py --json
```

On Windows x64, use PowerShell. Choose the check for your language. The Go example uses Zig 0.14.1 as the C compiler. With x64 MinGW-w64 GCC on PATH, set `$env:CC = 'gcc'` instead.

```powershell
python tools/doctor.py rust --template projects
$env:CGO_ENABLED = '1'
$env:CC = 'zig cc -target x86_64-windows-gnu'
python tools/doctor.py go --template projects
```

The Zig check covers the source framework with Zig 0.14.1.
Users of Zig 0.17.1 on Linux x64, Linux ARM64 and macOS ARM64 can [link the separate adapter](../bindings/zig17/README.md)
against a prebuilt SDK. The adapter has a smaller API.

Without language arguments the check covers all three. Choose `--template projects` (default) to search a review queue, `--template jobs` to browse 100,000 rows, `--template compose` for a multiline draft, or `--template counter` for the smallest example. The tool prints commands to create and test the selected app. Run each sequence from the SDK root. Pick a fresh directory name if the suggested one exists.

| Result | What to do |
| --- | --- |
| `ready` | Follow the printed commands to generate the app and run its headless tests. |
| `build` | Run the printed Zig command once to build the core and pixel archives, then generate the app. Rust and Go can share that build. |
| `blocked` | Fix the reported prerequisite and repeat the check. Other languages have independent results. |

For CI, `--json` returns `host` and a `checks` object keyed by language. Each entry contains `status`, `details` and `commands`. Exit code 0 means every requested path is ready or buildable, 1 means at least one is blocked, and 2 means invalid arguments. Require `status == "ready"` if your job expects prebuilt archives. Reports can contain local paths.

## What the check covers

The Rust and Go checks cover Linux x64, Linux ARM64, macOS ARM64 and Windows x64. They check the current host. To prepare a dependency for another machine, [generate it with `--target`](INSTALL-NATIVE.md#generate-a-movable-app) and test it on that machine.

| Language | What the check looks for |
| --- | --- |
| Zig | The version in `build.zig.zon` on PATH. A source build of the native archives also needs this version. |
| Rust | Rust 1.74+, Cargo and a matching native toolchain. Linux and macOS checks query `cc` and `ld`. On Windows use `x86_64-pc-windows-msvc` with Visual Studio C++ Build Tools and the Windows SDK. Rust can find MSVC outside PATH, so only a build confirms that the linker works. |
| Go | Go 1.20+, native `GOOS` and `GOARCH`, `CGO_ENABLED=1`, the configured C compiler and `ld`. Using `zig cc` supplies its own linker. On Windows use a MinGW-w64 x64 target. |

The check looks for the selected template, generator helpers, binding sources and notices. With a full SDK and an installed toolchain, no separate Zig build is required. The [eight standalone packages](INSTALL-NATIVE.md#choose-a-package) can be used directly without Python or the setup check.

## Fix a blocked result

- **Missing archive or header.** The generator prefers `dist/<host>`. It falls back to `zig-out` only if the host core archive is absent. Both archives are required for generation, even when the app uses only the core. Check [the filenames](INSTALL-NATIVE.md#core-and-optional-pixels) and restore both headers and both static archives from one SDK version. The check compares header contents, object formats and API markers. A Windows DLL import library cannot substitute for a static archive.
- **Outdated SDK.** Rebuild from source with `zig build native-static -Doptimize=ReleaseSafe` and pass `--prefix zig-out` to `tools/new.py` to select it explicitly. To use the default setup check again, restore or update the matching directory under `dist/`.
- **Rust override.** An absolute `TIDAL_LIB_DIR` can override even a generated dependency. The check validates the core archive at that path. Clear it with `unset TIDAL_LIB_DIR` or `Remove-Item Env:TIDAL_LIB_DIR` in PowerShell. Clear a stale `CARGO_BUILD_TARGET` too.
- **Wrong Go target.** Inspect `go env GOOS GOARCH CGO_ENABLED CC`. Clear cross-build overrides, enable cgo and check the compiler’s target before retrying.

The script reads SDK files and queries installed tools. It does not install dependencies, create projects, compile, link or open a terminal. Custom compiler wrappers and toolchain managers on PATH control their own behavior. Use [the release checks](COMPATIBILITY.md) for complete file verification and run the generated tests to confirm linking.
