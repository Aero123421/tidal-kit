# Contributing to Tidal Kit

[日本語](CONTRIBUTING.ja.md) · [Documentation](docs/README.md) · [Release evidence](docs/VALIDATION.md) · [Security reporting](SECURITY.md)

Welcome. A short reproduction on an unfamiliar terminal is as useful as a code change. Contributions in English and Japanese are welcome.

## Report a problem or propose a feature

- Describe the task and the smallest input that reproduces the behavior. Include your Tidal version, toolchain, OS, terminal name and version, viewport in columns and rows, and whether SSH, a multiplexer or an input method is involved.
- For text issues, include a short synthetic example that preserves the original code points. For a pipe, include what you expected on stdout, the actual result and the exit status. Remove tokens, personal paths and private transcripts. Send sensitive reports through the [private channel](SECURITY.md).
- For a new component, show how it would fit into a real application. Describe who owns the data, what cancellation does and how it should behave without a terminal.

## Make a small change

Use **Zig 0.14.1** for the source framework. There are no external Zig package dependencies. If you use the `ziglang==0.14.1` Python wheel, `python -m ziglang` can replace `zig` for direct commands. Some scripts invoke `zig` on PATH.

```sh
zig build projects
zig fmt --check build.zig build.zig.zon starter src examples bench tools/new.zig tools/check_emoji.zig
zig build test test-apps --summary all
zig build test test-apps -Doptimize=ReleaseSafe --summary all
(cd starter && zig build test install)
```

Skip the interactive command on a headless machine. Use `zig build projects -- --snapshot 60 17` to get a text grid. The [public Zig module](src/root.zig) links to the implementations. [Projects](examples/projects.zig) includes the model, input handling, drawing and tests in one file.

### Install selected applications

```sh
zig build apps -Dapp=choose -Dapp=plot
```

Repeat `-Dapp` to install just those application steps in `zig-out/bin`. Use `--prefix DIR` to write to `DIR/bin`. The step name `review` installs `tidal-review`. Omit `-Dapp` to install all standalone applications. The filter affects only `apps` and leaves previously installed files in place. An unknown or non-installable name fails the whole selection before installation. To run Coast, use `zig build coast`.

When both `dist` and `zig-out` exist, the launchers prefer the SDK. Use `sh demo.sh --local choose` or `.\demo.ps1 -Local choose` to run only your local build. For a custom prefix, invoke the program in `DIR/bin` directly.

### Run a focused test

In this checkout, use a substring of the Zig test name or module name. Use the application step name from `zig build --help`, such as `review` for the `tidal-review` executable.

```sh
zig build test -Dtest-filter=view_input_test --summary all
zig build test -Dtest-filter=view_layout_test -Dtest-filter=view_focus_test --summary all
zig build test-apps -Dtest-app=files -Dtest-filter=reload --summary all
zig build test-apps -Dtest-app=files -Dtest-app=logs --summary all
```

Repeat `-Dtest-filter` to include any of several substrings. The second command checks both layout and focus. To test other parts of a typed view, use `view_controls_test`, `view_editing_test` or `view_style_test`. `-Dtest-app` limits only the `test-apps` step.

Zig includes anonymous imports in the test count. A filtered suite fails if it runs no named tests. Filtered test binaries run again on a warm build. Compiled code stays cached. Run the unfiltered suites above before submitting a change.

To test a starter without replacing anything in `dist/zig`, run `python3 -I tests/zig_package.py --from-source`. It builds a temporary archive, checks all four generated projects after moving them and runs the full ReleaseSafe suites. It also applies the first edits from each generated README in the temporary projects, runs their tests again and checks the changed previews. The default invocation compares the archive with the local distribution.

Choose the smallest test that can reproduce the problem.

| Change | Check |
| --- | --- |
| Layout, focus or state | [Drive the real model](docs/TEST-SCREEN.md) at a normal and narrow size. Cover cancellation and a burst of input. |
| Text | Check clipping at each side of a wide glyph, cursor placement and split input. See [width](docs/TEXT-WIDTH.md) and [search](docs/TEXT-SEARCH.md). |
| Renderer | Check an unchanged frame, an overwrite, a resize and retry after a failed write. Count emitted bytes. |
| Terminal I/O | Add a pseudo-terminal case. Verify stdout, input mode, cursor visibility and restoration after both success and cancellation. |
| C, Rust or Go | Keep headers, native code, wrappers, examples and the [ABI baseline](tests/compat.c) in sync. Run an external consumer against both linkage modes. |
| Guide or starter | Run the commands outside the repository. Keep the [English](README.md) and [Japanese](README.ja.md) snippets in sync. |

## Check the affected clients

These examples use a POSIX shell. Select the checks that apply to your change. They assume Python 3.9+, a C11 compiler, Node.js 20+ and npm. Rust and Go setup is covered in [native installation](docs/INSTALL-NATIVE.md). See the [workflow](.github/workflows/ci.yml) for platform-specific commands.

```sh
python3 tools/versions.py
zig build native native-static apps wasm pixels studio-web demo-web -Doptimize=ReleaseSafe
zig build docs
python3 tests/compat.py
python3 tests/portable_outputs.py
python3 tests/projects.py
python3 tests/integration.py --prefix zig-out
python3 tests/terminal_io.py --prefix zig-out
python3 tests/commands.py zig-out/bin/commands
```

For the JavaScript and browser clients, update the bundled assets after changing the renderer. Rebuild the tour after changing Projects. Review generated changes before submitting them.

```sh
cp zig-out/lib/tidal.wasm zig-out/lib/pixel.wasm bindings/js/
python3 playground/build.py
python3 playground/session.py
python3 playground/studio.py
python3 playground/demo.py
zig build tour > docs/tour.svg
zig build coast -- --svg > docs/coast.svg
zig build coast -- --still-svg > docs/coast-still.svg
zig build coast -- --stats
zig build changes -- --sample --split --svg --height 13 > docs/changes.svg
zig build changes -- --sample --split --svg --width 48 --height 15 > docs/changes-narrow.svg
sh tests/check.sh
sh tests/pixel_smoke.sh
(cd bindings/react && npm ci --ignore-scripts && npm run check && npm test && npm run build:example && python3 test-session.py)
python3 -I tests/cross_language.py --prefix zig-out
(cd bindings/solid && npm ci --ignore-scripts && npm run check && npm test)
sh tests/packages.sh
```

On Linux x86-64, test the C, Rust, Go and Python starters from a local SDK with `python3 -I tests/native_starters.py --prefix zig-out`. The tests move the projects to paths with spaces and Japanese text before building them offline. For a Python CLI change, run `python3 -I tests/python_widgets.py --prefix zig-out` and `python3 -I tests/python_cli.py --prefix zig-out`.

[Portable output checks](tests/portable_outputs.py) compile C clients and run the same scenarios in Node with Wasm. They compare bytes, including full-screen and inline test sessions, editing results, pointer events, SVG, RGB and PNG output. Run this on any of the four native targets with Zig 0.14.1, Python and Node. It needs no npm install or terminal. For a static release build, pass `--prefix dist/linux-x64 --static` with your target directory.

To test the static archives in a local build, run `python3 -I tests/link_clients.py --prefix zig-out --static --run`. It links small grid and pixel programs separately, then checks the complete C ABI in one executable. Use `--report PATH` to record checksums and execution status in a new JSON file.

Before changing Linux shared-library linkage, compare against the previous SDK on the same architecture. After building `native pixels wasm`, run `python3 -I tests/compat.py --prefix zig-out --previous-linux /path/to/previous/dist/linux-x64` (use `linux-arm64` on arm64). This also requires `nm`. The test compares dynamic exports, links a C caller against each old library, then runs it with the new build. A fresh build alone can hide missing runtime functions by resolving them from another library.

You can check a target you cannot run locally. These commands use an isolated prefix for Apple silicon. Omit `--static` from either check to link against the shared libraries. A link-only pass leaves execution, console behavior and output comparisons to a matching host.

```sh
zig build native native-static pixels -Dtarget=aarch64-macos -Doptimize=ReleaseSafe --prefix zig-out/mac
python3 -I tests/link_clients.py --prefix zig-out/mac --target macos-arm64 --static
python3 -I tests/portable_outputs.py --prefix zig-out/mac --link-only macos-arm64 --static
```

[Cross-language checks](tests/cross_language.py) use Linux, Zig 0.14.1, C11, C++17, Rust, cgo, Python and Node.js 20 or later. The suite runs each JavaScript client directly and checks its TypeScript counterpart with strict compilation. Set `TSC` to the path to `tsc` (tested with 5.9.3) or install the React development dependencies as above. Run `python3 -I tests/cross_language.py --list` for the cases. To check a change to editing and layout with just the shared library use `python3 -I tests/cross_language.py --only editor --only arrange --link shared`. Python always loads the shared library. JavaScript and TypeScript use Wasm.

React, Solid and the package tests need their npm dependencies. Set `npm_config_offline=true` to use an already populated cache. The [browser tests](playground/README.md) also need Playwright and Chromium.

## Rehearse a release

For the complete 28-artifact candidate, follow the [release assembly and verification guide](docs/RELEASE-INTEGRITY.md#prepare-a-candidate) after building `dist/`. Run `python3 -I tools/release.py --out release/candidate --manylinux` in a clean checkout with [auditwheel and patchelf](docs/WHEELS.md) installed. The manual CI workflow compares the full directory against an independent rebuild. Its optional provenance step is disabled by default. The smaller `tools/package.py` rehearsal below covers the full SDK and eight single-target Rust and Go archives.

These commands build local artifacts on Linux x86-64. They do not publish packages or sign binaries. The full SDK contains prebuilt native libraries for four targets, static archives for all four targets, local package archives, sources, guides and the AI coding skill. Use `python3 tools/zig_package.py` to build only the Zig source archive. Add `--output-dir zig-out/packages` to try a change while keeping the copy in `dist/zig` intact.

```sh
sh tools/build_dist.sh
python3 tests/zig_package.py
python3 tests/embed_zig.py
python3 -I tests/doctor.py
python3 -I tests/native_starters.py
python3 -I tests/native_library.py
python3 -I tests/doc_links.py
python3 tests/documentation.py --prefix dist/linux-x64
python3 tests/widgets_parity.py --prefix dist/linux-x64
for suite in native_apps jobs workers compose review_parity; do
  python3 "tests/$suite.py" --prefix dist/linux-x64
  python3 "tests/$suite.py" --prefix dist/linux-x64 --static
done
python3 tests/static_clients.py
python3 tests/link_clients.py --all-targets
python3 tests/link_clients.py --run
python3 tools/package.py --out release
(cd release && sha256sum -c TidalKit-2.1.0.zip.sha256 tidal-kit-*-2.1.0-*.tar.gz.sha256)
python3 -I tests/native_library.py --archives release -v
```

The eight [standalone archives](docs/INSTALL-NATIVE.md#choose-a-package) sit beside the SDK ZIP. The archive test compares each member with its SDK source, unpacks the host archives and builds the Rust and Go examples in their READMEs. It moves the local dependencies, runs without a shared Tidal library and exercises Go vendoring.

### Compare a clean build with the SDK

The manual [release rehearsal](.github/workflows/ci.yml) builds twice. The first job uploads the SDK as a workflow artifact. Four runners test the same ZIP, check their target identities and upload one host report each. Use [host checks](docs/HOST-CHECK.md) to compare the reports with the manifest you intend to publish. The second build starts from a Git archive without the generated Wasm modules or HTML pages and uses empty caches. For a local check, use Zig 0.14.1 and a fresh checkout of the same revision. From its root, point `sdk` to the unpacked distribution.

```sh
sdk=/absolute/path/to/extracted/tidal-kit
fresh=$(mktemp -d)
ZIG_GLOBAL_CACHE_DIR="$fresh/cache" ZIG_LOCAL_CACHE_DIR="$fresh/local" sh tools/build_dist.sh
python3 -I "$sdk/tools/verify.py" --compare-build "$PWD" --report "$fresh/rebuild.json"
```

The verifier checks the distribution manifest, then compares the applications, libraries and headers for all four targets, both Wasm modules and all four offline pages. It reads these files without running the rebuilt programs. A mismatch lists the affected paths. Different toolchains may produce different bytes. The result describes the selected build outputs. Use the [archive checks](tests/bundles.py) for the language packages.

The optional `--report` writes a new JSON file only when every hash matches.
It lists each build output, the corresponding SDK path and their shared
SHA-256. Match `manifest_sha256` to the digest of the SDK's `SHA256SUMS`
file to identify the exact distribution. Choose an unused filename.

To check the packaging step too, use the same versions of Python, Node.js
and npm that created the first archives. Set `original` to the directory
that contains the SDK ZIP and the eight native dependency archives.

```sh
original=/absolute/path/to/release
python3 -I tools/package.py --out "$fresh/repacked"
for file in "$original"/*.zip "$original"/*.tar.gz; do
    cmp "$file" "$fresh/repacked/${file##*/}" || exit 1
done
```

To repeat the permissions check from CI, run the second packaging step in
the disposable source tree with `umask 077` and executable `bindings/js/*.wasm`
files. npm selects the files for each package. The SDK stores its command
entry points as 0755 and data files, including Wasm, as 0644.

If an archive differs, compare the unpacked files first. Two ZIP files can
hold the same data with different timestamps, file modes or compression.

### Test the unpacked SDK

Extract the SDK ZIP to a new directory and test the copies a user would receive.

```sh
temp=$(mktemp -d)
unzip -q release/TidalKit-2.1.0.zip -d "$temp"
cd "$temp/tidal-kit"
python3 tools/verify.py --terminal --expect-host linux-x64
python3 -I tools/host_check.py --require-all
python3 -I tests/bundles.py
python3 tests/compat_wheel.py --wheel dist/wheels/*linux_x86_64.whl
sh tests/packages.sh --archives
```

For the exact candidate, add `--reports` to `tests/bundles.py` to compare the binaries and benchmark inputs with the recorded hashes. Different toolchains can produce different bytes. Document the environment for any new measurements and retain the underlying reports.

### Compare host reports

Extract the same trusted ZIP on each machine. Save one report per target,
for example `python3 -I tools/host_check.py --require-all --out ../linux-x64.json`.
Bring the reports together beside one extracted `tidal-kit` directory and run
the following from that directory.

```sh
python3 -I tools/host_check.py --compare ../linux-x64.json ../macos-arm64.json
```

The command rechecks the local files, compares the manifest hashes and
checks each summary against its five results. It runs no sample programs.
In this example, Linux arm64 and Windows x64 appear as `missing`. Add their
reports and pass `--require-all` to require all four targets to pass.

Missing targets or skipped checks produce `partial`, which exits with 1
under `--require-all` and 0 otherwise. A failed check always exits with 1.
Conflicting, duplicate or malformed reports exit with 2. Use reports from
trusted machines. Matching hashes cannot authenticate a report.

### Record an endurance run

On Linux x86-64, save the inputs before running a long test. Work from a
single checkout with a built SDK. Use a fresh directory for each run so
an interrupted command leaves earlier measurements intact.

```sh
out=$(mktemp -d)
python3 -I tests/bundles.py --endurance-inputs > "$out/inputs.sha256"
zig build soak -j1 -Doptimize=ReleaseSafe -- 3600 > "$out/grid.txt"
python3 -I tests/platform_images.py --prefix dist/linux-x64 --seconds 3600 > "$out/images.txt"
node bench/session.mjs --seconds 3600 > "$out/session.json"
sha256sum -c --quiet "$out/inputs.sha256"
```

The commands run one at a time. For a concurrent run, start them in
separate shells with the same `out` path and check the hashes once all
three have exited. Keep the duration, host load and revision with the logs.
Use `30` seconds for a quick check.

## Send a pull request

Explain what users can do after the change, how to reproduce it and which checks ran. Include a text snapshot or a short recording for a visual change and a migration example for a public API change. Distinguish native, emulated, cross-linked and untested platforms. Report failures and limitations explicitly. The [pull request template](.github/PULL_REQUEST_TEMPLATE.md) has a short checklist.

Maintainers can follow the [publishing runbook](docs/PUBLISHING.md) for first-time setup, protected releases and retries.
