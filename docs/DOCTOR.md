# Check your setup before creating an app

[日本語](DOCTOR.ja.md)

From this checkout or a current full SDK, `./tidal doctor js` prints launcher commands to create, test, preview and package a viewer. Use `./tidal doctor rust go --portable` to check all four native library sets before sharing a project. JSON output includes `project_commands` for the launcher and `commands` for the underlying tools. On Windows use `python tidal` instead of `./tidal`.

From a source checkout or the extracted full SDK ZIP, run the [offline check](../tools/doctor.py) with Python 3.9+. Select the language and template you want. The check prints commands to create a project and try it without a terminal. Run each sequence from the SDK root and choose a new directory under an existing parent.

```sh
python3 tools/doctor.py c python
python3 tools/doctor.py --template snippets
python3 tools/doctor.py rust go --template jobs
python3 tools/doctor.py --json
```

With no arguments, the check covers all seven languages. With only `--template`, it checks the languages that offer that template. Naming an incompatible pair explicitly, such as `c --template snippets`, gives a blocked result. The first template in each row is the **doctor default**. The separate `tools/new.py` generator defaults to `counter` for all four languages it supports.

With the full SDK ZIP, omit `--prefix` to use the libraries in `dist/<target>`. If you already ran `zig build native-static` in a checkout, you can check that local build explicitly.

```sh
python3 tools/doctor.py rust go --template jobs --prefix zig-out --json
```

For Rust, Go, C or Python, `--prefix` selects an existing native SDK directory. Relative paths start in your current directory. The printed `tools/new.py` commands use the same directory by absolute path. A missing or incompatible library gives `blocked` without trying another directory. If you also check Zig, JavaScript or TypeScript, their checks are unchanged.

| Language | Templates | What to have installed |
| --- | --- | --- |
| [Zig](STARTERS.md) | `projects`, `counter`, `jobs`, `compose` | Zig 0.14.1 on PATH. The [Zig-only archive](../starter/README.md) works directly without Python. The [Zig 0.17.1 adapter](../bindings/zig17/README.md) is separate. |
| [Rust](INSTALL-NATIVE.md) | `projects`, `counter`, `jobs`, `compose` | Rust 1.74+, Cargo and native linking tools. Use MSVC with the Windows SDK on Windows x64. |
| [Go](INSTALL-NATIVE.md) | `projects`, `counter`, `jobs`, `compose` | Go 1.20+, native `GOOS` and `GOARCH`, `CGO_ENABLED=1` and a C compiler with a linker. |
| [C](C.md) | `counter`, `queue` | C11 compiler and linker. Use `cc` and `ld` on Linux or macOS. On Windows use a Visual Studio x64 Developer Command Prompt with `cl`, `link` and the Windows SDK. |
| [Python](../bindings/python/README.md) | `counter`, `snippets` | 64-bit Python 3.9+ with `ctypes`. The generator copies a local package. No pip install is needed. |
| JavaScript (`js`) | `dashboard`, `pixels`, `agent`, `session`, `embed` | Node.js 20+ and npm. The SDK supplies the [local package](../bindings/js/README.md) and Wasm files. |
| TypeScript (`ts`) | `palette` | Same as JavaScript, plus Node.js with type stripping enabled or `tsc` 5.5+ on PATH. |

On Windows x64 use `python` for the check. For Go, the PowerShell example uses Zig 0.14.1 as a C compiler with a bundled linker. With x64 MinGW-w64 GCC on PATH, use `$env:CC = 'gcc'` instead.

```powershell
python tools/doctor.py python --template snippets
python tools/doctor.py rust --template projects
$env:CGO_ENABLED = '1'
$env:CC = 'zig cc -target x86_64-windows-gnu'
python tools/doctor.py go --template projects
```

## Read the result

| Result | Next step |
| --- | --- |
| `ready` | Follow the printed commands. For C, compile and check the plain snapshot. For Python, run the bundled unit test and snapshot. |
| `build` | Run the printed Zig 0.14.1 build first. Rust, Go and C share `native-static`. Python needs `native pixels`. A matching full SDK already contains these libraries. |
| `blocked` | Fix the reported prerequisite and repeat the check. Other languages have independent results. |

For CI, `--json` returns `host` and `checks` keyed by language. Each entry contains `status`, `details` and `commands`. Reports can include local paths. Exit code 0 means every requested starter is ready or buildable, 1 means at least one is blocked, and 2 means invalid arguments. Require `status == "ready"` for prebuilt libraries.

In this checkout, generated Rust apps have their own Cargo workspace and the printed Go commands set `GOWORK=off` for one process. See [how to join a parent workspace](STARTERS.md#try-a-starter-inside-a-parent-workspace) if you want to develop the app alongside existing modules.

## Fix a blocked result

The Rust, Go, C and Python checks target the current host on Linux x64 or ARM64, macOS 13+ on ARM64 and Windows x64. To prepare another machine’s dependency, use `tools/new.py` with `--target` and test there.

- **Missing or stale binaries.** The generator prefers `dist/<target>`. It only falls back to `zig-out` when the host’s core library of the required kind is absent. Restore the core and pixel libraries from one SDK. Rust, Go and C need matching headers and static libraries. Windows packages both APIs in `tidal_static.lib`. C also needs `tidal_app.h`. Python needs both shared libraries for the same platform. A Windows DLL import library cannot replace a static archive.
- **Local rebuild.** Use `zig build native-static -Doptimize=ReleaseSafe` for Rust, Go or C, or `zig build native pixels -Doptimize=ReleaseSafe` for Python. Pass `--prefix zig-out` to `tools/doctor.py` and `tools/new.py` to use the rebuilt libraries while keeping `dist/` intact. If the preferred build is stale, both commands check the local files before suggesting them. They leave the project directory untouched until you choose a valid build.
- **Rust override.** An absolute `TIDAL_LIB_DIR` can override a generated dependency. Clear it with `unset TIDAL_LIB_DIR` or `Remove-Item Env:TIDAL_LIB_DIR` in PowerShell. Clear a stale `CARGO_BUILD_TARGET` too.
- **Wrong Go target.** Inspect `go env GOOS GOARCH CGO_ENABLED CC`. Clear cross-build overrides, enable cgo and check the compiler target.
- **Python binding mismatch.** Restore `bindings/python/tidal.py` from the same SDK as `build.zig.zon`. Run the check with the 64-bit Python interpreter you will use for the starter, including its standard `ctypes` module.
- **Invalid WebAssembly.** Restore both `bindings/js/tidal.wasm` and `bindings/js/pixel.wasm` from the matching package. Node checks the module structure, memory and essential exports without running either module or importing package code. The separate `tidal doctor` command runs a rendering test with the installed package.

Keep the generated `.gitignore` files when committing a Zig, C, JS or TS app. They preserve the bundled SDK files even when a parent repository ignores `vendor/`, `lib/`, `*.bin`, `*.a` or `*.wasm`.

The check inspects SDK files and queries installed tools. It does not install dependencies, create projects, build apps, load native libraries or open a terminal. Toolchain managers and wrappers on PATH control their own behavior. Run the printed commands to verify the setup. See the [release checks](COMPATIBILITY.md) for distribution verification.
