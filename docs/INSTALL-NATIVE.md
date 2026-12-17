# Install Tidal Kit 2.1 for Rust or Go

Download the full SDK ZIP or a standalone package from the [v2.1.0 release](https://github.com/Aero123421/tidal-kit/releases/tag/v2.1.0). Static linking embeds the Tidal runtime in your executable, so you can deploy it without a separate Tidal shared library or loader path. The target still needs a compatible OS, CPU and system libraries.

For a new app, start with [the generator](#generate-a-movable-app). To try the SDK first, [run Projects](#run-projects-directly-from-the-sdk). Use the [offline setup check](DOCTOR.md) to diagnose a missing tool or archive.

If you have the current source or a full SDK built from it, [`tidal vendor`](DISTRIBUTION.md#add-the-framework-to-existing-code) prepares a dependency inside an existing app. A [portable dependency](PORTABLE-DEPS.md) works across all four targets. For Cargo and Go module installs after publication, see [registry packages](REGISTRY-NATIVE.md).

## Add Tidal to an existing CLI

Keep one target’s static dependency with your source. Build and move your project without the full SDK or a Zig installation. Run the commands below **from the app root**. For offline builds, have any other dependencies available locally.

### Choose a package

**Standalone archives** require only your language toolchain and native build tools. The [packaging step](../CONTRIBUTING.md) writes eight packages beside the full SDK ZIP. Pick one column and one target. Each package includes the binding, static libraries, headers, licenses, notices and a runnable README. Windows bundles both APIs in `tidal_static.lib`. Linux and macOS ship separate core and pixel archives.

| Target | Rust | Go |
| --- | --- | --- |
| Linux x86-64 | `tidal-kit-rust-2.1.0-linux-x64.tar.gz` | `tidal-kit-go-2.1.0-linux-x64.tar.gz` |
| Linux ARM64 | `tidal-kit-rust-2.1.0-linux-arm64.tar.gz` | `tidal-kit-go-2.1.0-linux-arm64.tar.gz` |
| macOS 13+ on ARM64 | `tidal-kit-rust-2.1.0-macos-arm64.tar.gz` | `tidal-kit-go-2.1.0-macos-arm64.tar.gz` |
| Windows x64 | `tidal-kit-rust-2.1.0-windows-x64.tar.gz` | `tidal-kit-go-2.1.0-windows-x64.tar.gz` |

**Full SDK or source checkout.** Generate the same dependency with Python 3.9+ and `tools/new.py --library`. From a checkout, first run `zig build native-static -Doptimize=ReleaseSafe` with Zig 0.14.1 at the SDK root. The examples assume the app and `tidal-kit` share a parent directory. To select that build from the app root, append `--prefix ../tidal-kit/zig-out` to the `--library` commands below. See [platform coverage](#platform-coverage) for preview targets.

For a standalone archive, place the matching tarball and its `.sha256` file in the app root. Check the checksum against an independently trusted copy. For example, on Linux x86-64, use the following with `language=rust` or `language=go`.

```sh
language=rust
file=tidal-kit-$language-2.1.0-linux-x64.tar.gz
sha256sum -c "$file.sha256" &&
  mkdir -p third_party &&
  mkdir third_party/tidal &&
  tar -xzf "$file" --strip-components=1 -C third_party/tidal
```

On macOS arm64 change the target suffix and use `shasum -a 256 -c "$file.sha256"`. On Windows x64 use PowerShell with `tar.exe` and the trusted checksum for your language.

```powershell
$language = 'rust'
$file = "tidal-kit-$language-2.1.0-windows-x64.tar.gz"
$expected = ((Get-Content -Raw "$file.sha256") -split '\s+')[0]
if ((Get-FileHash $file -Algorithm SHA256).Hash -ne $expected) { throw 'Checksum mismatch' }
New-Item -ItemType Directory -Path third_party -Force -ErrorAction Stop | Out-Null
New-Item -ItemType Directory -Path third_party/tidal -ErrorAction Stop | Out-Null
tar.exe -xzf $file --strip-components=1 -C third_party/tidal
if ($LASTEXITCODE) { throw 'Extraction failed' }
```

After extraction, skip the Python generator and go straight to the manifest for [Rust](#rust-path-dependency) or [Go](#go-local-module).

Both formats select the bundled static library automatically. You can omit the `static` feature and `tidal_static` build tag. Existing static flags still work. [Direct imports of the full SDK](#link-directly-to-a-sibling-sdk) have different defaults.

### Rust path dependency

Use Rust 1.74+, Cargo and a native linker. If starting from the full SDK or a checkout, generate the dependency first.

```sh
mkdir -p third_party
python3 ../tidal-kit/tools/new.py rust third_party/tidal --library
```

Add the following entry under `[dependencies]` in `Cargo.toml`.

```toml
tidal-kit = { path = "third_party/tidal" }
```

Use `tidal_kit` in imports, as in the [picker example](../bindings/rust/examples/pick.rs). Unset `TIDAL_LIB_DIR` if it points at another SDK. Run `cargo test --offline` and `cargo build --offline`.

The generated library also works as a local Cargo package. To verify an archive, put a clean copy outside other Cargo workspaces and run `cargo package --offline --features pixels` inside it. Cargo extracts the crate and checks that it builds. Its target marker, headers, static libraries, license and font notices travel with the source. The package works only for the stated target. Store packages for different targets separately because the crate filenames are identical.

The SDK crate has registry publication disabled. To distribute your app, ship its executable and notices or include the path dependency with its sources. Cargo requires a registry version of each dependency for an app published to a registry.

### Go local module

Use Go 1.20+, cgo and a C compiler. If starting from the full SDK or a checkout, generate the dependency first.

With `go mod vendor` keep the relative replacement path after `=>` free of spaces. This also applies to a dependency generated with `--library`. Go 1.20 and 1.24.4 can build with a quoted space in that path and then report “inconsistent vendoring” after you vendor. A parent directory such as `~/My Projects` is fine when the replacement itself reads `./third_party/tidal`.

```sh
mkdir -p third_party
python3 ../tidal-kit/tools/new.py go third_party/tidal --library
```

Add the following lines to `go.mod`.

```go
require github.com/Aero123421/tidal-kit/bindings/go/v2 v2.1.0
replace github.com/Aero123421/tidal-kit/bindings/go/v2 => ./third_party/tidal
```

Import `github.com/Aero123421/tidal-kit/bindings/go/v2` as in the [picker example](../bindings/go/cmd/pick/main.go). Run `go test ./...` and `go build ./...`.

If you already use Go vendoring, run `go mod vendor` after adding the import. It copies the headers and static libraries into the vendored package. You can build with `go build -mod=vendor ./...` without any SDK paths or extra cgo flags. Keep the generated module available for future vendor refreshes.

### Core and optional pixels

You can display packed RGB24 images in terminal cells with just the core library. Enable the pixel renderer for a drawing surface, PNG decoding and font rendering. Keep the headers and libraries from the same SDK version and target.

| Native files | Core | Optional renderer |
| --- | --- | --- |
| Header | `tidal.h` | `tidal_pixels.h` |
| Linux and macOS | `libtidal_static.a` | `libtidal_pixels_static.a` |
| Windows x64 | `tidal_static.lib` | Separate object in `tidal_static.lib` |

- For Rust add `features = ["pixels"]` to the bundled dependency in `Cargo.toml`. When using the original SDK binding directly, use `features = ["static", "pixels"]`.
- For Go use `go build -tags tidal_pixels ./...` with a bundled dependency. When using the original SDK binding directly, use `go build -tags 'tidal_static,tidal_pixels' ./...`.

### Commit and update the dependency

Commit the whole dependency directory, including the headers and static libraries. Check that your repository’s ignore rules allow the archives in every copy you ship. Distribute `LICENSE` and `NOTICE` with the executable. Include `LICENSE-Inter.txt` when shipping the pixel renderer. In the full SDK the font license is in `src/fonts/`.

To upgrade, generate the dependency from the new SDK in a fresh directory. For example, for Go run the following from your app root.

```sh
python3 ../tidal-kit/tools/new.py go third_party/tidal-next --library
```

For Rust use `rust` in place of `go`. Point your manifest to `third_party/tidal-next`, using the version and import path in its generated README. Rebuild and test before retiring the old copy. For Go, refresh `go mod vendor` if applicable. Keep `link.go` with the archive. It includes a digest so a change to the library also changes the Go build inputs. If you replace only the archive manually, run `go build -a ./...` to force a rebuild.

## Generate a movable app

Use Python 3.9+ at the SDK root and either Rust 1.74+ with Cargo and a native linker or Go 1.20+ with cgo and a C compiler. The full SDK ZIP supplies the target libraries. From a checkout, run `zig build native-static -Doptimize=ReleaseSafe` first and append `--prefix zig-out` to both the `doctor.py` and `new.py` commands below. This selects your build even if `dist/` contains an older SDK. Keep the root `include/` directory and bindings from the same checkout.

**Linux or macOS**

```sh
python3 tools/doctor.py rust --template projects
python3 tools/new.py rust queue --template projects
(cd queue && cargo test --offline && cargo run --offline -- --snapshot)

CGO_ENABLED=1 python3 tools/doctor.py go --template compose
python3 tools/new.py go draft --template compose
(cd draft && CGO_ENABLED=1 go test ./... && CGO_ENABLED=1 go run . --snapshot)
```

**Windows x64 preview** in PowerShell. For Rust, select `x86_64-pc-windows-msvc` and install Visual Studio C++ Build Tools and the Windows SDK. For Go, use 64-bit Go with cgo and a MinGW-w64 compiler. The Go example uses Zig 0.14.1 as the C compiler. If you already have an x64 MinGW-w64 GCC toolchain, set `$env:CC = 'gcc'` instead.

```powershell
Remove-Item Env:TIDAL_LIB_DIR -ErrorAction SilentlyContinue
python tools/doctor.py rust --template projects
python tools/new.py rust rust-queue --template projects
Push-Location rust-queue
cargo test --offline
cargo run --offline -- --snapshot
Pop-Location
```

```powershell
$env:CGO_ENABLED = '1'
$env:CC = 'zig cc -target x86_64-windows-gnu'
python tools/doctor.py go --template projects
python tools/new.py go go-queue --template projects
Push-Location go-queue
go test ./...
go run . --snapshot
Pop-Location
```

For an existing app, create `third_party` first, then run `python ../tidal-kit/tools/new.py rust third_party/tidal --library` or replace `rust` with `go`. Follow the same manifest instructions above.

Omit the snapshot argument to try Projects in a terminal. Both languages have the same four starting points.

| Template | Try it | The generated test checks |
| --- | --- | --- |
| `counter` (default) | Enter or click to count. Esc quits. | Enter changes the visible count. |
| `projects` | Enter prints the selection. Tab then Enter opens Review. | Filtering, confirmation, cancellation and focus restoration. |
| `jobs` | Press End to jump to the last of 100,000 jobs, then Enter. | The selection returns the expected ID. |
| `compose` | Type multiple lines, then Ctrl+S. Esc cancels. | Pasting a control key cannot submit the draft. |

Edit `src/main.rs` or `main.go`. Keep `sdk/` in your source tree. The binding directory under `sdk/bindings/` includes the static libraries, both headers and a `.gitignore` exception for each archive. Every generated project includes `skills/tidal-kit/SKILL.md`.

To vendor just the generated Go app, run `GOWORK=off go mod vendor` and `GOWORK=off go test -mod=vendor ./...` at its root. To share a vendor directory across a Go 1.22+ workspace, include the app in `go.work`, run `go work vendor` from the workspace root and leave workspace mode enabled when testing. Both headers and archives travel with the module. Refresh the vendor directory when you upgrade.

There are no absolute SDK paths. You can rename or move the directory. Change the initial package name `tidal-app` in Cargo or module path `example.com/tidalapp` in Go to suit your project. The generator refuses existing destinations. The parent directory must exist. A write error can leave a partial directory.

The [generator](../tools/new.py) selects `dist/<target>` for the host, falling back to `zig-out` only if the host core archive is missing. Use `--prefix zig-out` to select a local build explicitly. The prefix must contain `include/` and `lib/`. Clear `TIDAL_LIB_DIR` to keep Rust on the generated app’s own archives.

To prepare files for another machine, pass `--target linux-x64`, `linux-arm64`, `macos-arm64` or `windows-x64`. For example, `python3 tools/new.py rust win-queue --template projects --target windows-x64` copies the Windows dependency from the full SDK. This selects the files to ship. Build and test on a matching host or configure a cross-toolchain separately.

### Build inside an existing workspace

The generated app is a standalone project. If you place it under a workspace, decide whether it should join that workspace.

- **Rust.** To build independently, keep the app’s `[workspace]` line. If the parent includes the app through a glob such as `members = ["tools/*"]`, add its relative path to the parent’s `workspace.exclude` list. For an app at `tools/queue`, use `exclude = ["tools/queue"]` if there is no existing list. This also works with v2.0.0 apps without `[workspace]`. To join the parent, remove the app’s `[workspace]` line if present and include its path in the parent’s `workspace.members`.
- **Go.** If a parent `go.work` omits the app, run `go work use ./tools/draft` from the workspace root, adjusting the path. To build independently, run `GOWORK=off go test ./...` and `GOWORK=off go build .` from the app directory. If two modules use different `replace` paths for the binding, one `replace` in `go.work` can select a shared copy.

If `go build .` reports `error obtaining VCS status`, check that `git status`
works in the app directory. An extracted project can inherit an incomplete
Git directory from a parent. To build a local binary without revision
metadata, use `go build -buildvcs=false .`. The archive and linking mode
stay the same.

## Run Projects directly from the SDK

Start at the SDK root. **With the full SDK ZIP, skip the Zig build.** A source checkout needs Zig 0.14.1 to build the archive and header under `zig-out`.

```sh
zig build native-static -Doptimize=ReleaseSafe
```

Choose one of the following commands on Linux x86-64.

**Rust 1.74+** requires Cargo and a native linker.

```sh
cargo run --manifest-path bindings/rust/Cargo.toml --locked --offline --features static --example projects
```

**Go 1.20+** requires cgo and a C compiler.

```sh
(cd bindings/go && CGO_ENABLED=1 GOTOOLCHAIN=local GOPROXY=off go run -tags tidal_static ./cmd/projects)
```

Type `release` to preview the release notes. Enter prints the selected label after terminal cleanup. Esc cancels. For a plain text grid without a terminal, append `-- --snapshot` to the Cargo command or put `--snapshot` after `./cmd/projects` inside the parentheses. To exercise input and timing in CI, use [the test screen](TEST-SCREEN.md).

## Link directly to a sibling SDK

To share a single SDK across multiple apps, reference its bindings directly. The examples assume your app and the SDK directory named `tidal-kit` share a parent directory. Adjust the relative path if needed.

### Rust

Add this entry under `[dependencies]` in your app’s `Cargo.toml`.

```toml
tidal-kit = { path = "../tidal-kit/bindings/rust", features = ["static"] }
```

In a new binary crate, copy [Projects](../bindings/rust/examples/projects.rs) or the [CLI picker](../bindings/rust/examples/pick.rs) to `src/main.rs`. Run `cargo build --offline --release`. Use `tidal_kit` in imports. See the [Rust component guide](RUST-COMPONENTS.md) for layout, widgets and events.

### Go

Add these lines to your app’s `go.mod`. Keep `/v2` on the module and import paths. The local directory ends in `bindings/go`.

```go
require github.com/Aero123421/tidal-kit/bindings/go/v2 v2.1.0
replace github.com/Aero123421/tidal-kit/bindings/go/v2 => ../tidal-kit/bindings/go
```

In a new module, copy [Projects](../bindings/go/cmd/projects/main.go) or the [CLI picker](../bindings/go/cmd/pick/main.go) to `main.go`. Build from your module root.

```sh
CGO_ENABLED=1 GOPROXY=off GOTOOLCHAIN=local go build -tags tidal_static -o my-app .
```

Keep the tag on subsequent builds and tests. If you replace the archive or [switch to a local build](#switch-from-the-bundled-archive-to-a-local-build), pass `-a` on the next build to bypass cached objects. See the [Go component guide](GO-COMPONENTS.md) for layout, widgets and events.

### Go vendoring with a sibling SDK

Keep the replacement path written after `=>` free of spaces when using `go mod vendor`. With Go 1.24.4 a quoted path such as `"../pkg SDK/bindings/go"` can build directly but produce an “inconsistent vendoring” error after vendoring. Use a relative path such as `../tidal-kit/bindings/go` or generate the [local module](#go-local-module) at `./third_party/tidal`, then rerun `go mod vendor`. Parent directories outside the relative path can contain spaces.

Skip these flags if you used [the self-contained local module](#go-local-module). When the replacement points directly at `bindings/go`, `go mod vendor` copies the Go package, `LICENSE` and `NOTICE`. The C header and native archive live outside the module. Point cgo at the matching SDK when building or testing in vendor mode. From your app directory, with the full Linux x86-64 SDK alongside it, run the following after adding the import and the `go.mod` entries above.

```sh
go mod vendor
prefix="$PWD/../tidal-kit/dist/linux-x64"
export CGO_ENABLED=1
export CGO_CFLAGS="\"-I$prefix/include\""
export CGO_LDFLAGS="\"-L$prefix/lib\""
go build -mod=vendor -tags tidal_static -o my-app .
go test -mod=vendor -tags tidal_static ./...
```

For a local source build use `prefix="$PWD/../tidal-kit/zig-out"` instead. Keep both directories available on your build machine. The installed executable needs neither. If you distribute the executable, include the SDK’s `LICENSE` and `NOTICE` with it.

### Switch from the bundled archive to a local build

If you already built your app with the SDK archives in `dist`, updating `zig-out/lib` with `zig build native-static -Doptimize=ReleaseSafe` can leave your app linked to the old archive. After running Zig at the SDK root, return to your app directory and run the command for your language.

```sh
# Rust — tell Cargo which archive directory to use
TIDAL_LIB_DIR="$PWD/../tidal-kit/zig-out/lib" cargo build --offline --release

# Go — force a rebuild even if the output file already exists
CGO_ENABLED=1 GOPROXY=off GOTOOLCHAIN=local go build -a -tags tidal_static -o my-app .
```

Cargo tracks `TIDAL_LIB_DIR` and the selected archive’s modification time. Replacing the archive in place while preserving an older timestamp can leave the old runtime linked. After such a replacement, run `cargo clean --offline -p tidal-kit` from your app directory, then repeat the build.

Go can reuse an existing executable when only the native library changes. Use `go test -a -count=1 -tags tidal_static ./...` to recheck tests after a switch.

## Platform coverage

| SDK directory | Native libraries | Validation |
| --- | --- | --- |
| `dist/linux-x64` | Static and shared | Primary runtime target, including offline installs |
| `dist/linux-arm64` | Static and shared | Preview with [selected checks under QEMU](ARM64.md), including shared Go tests |
| `dist/macos-arm64` | Static and shared | Cross-built preview for macOS 13+ |
| `dist/windows-x64` | Static and shared | [Rust MSVC](../bindings/rust/README.md#windows-x64-preview) and [Go cgo](../bindings/go/README.md#windows-x64-preview) preview, cross-built and tested headlessly under Wine |

The [Windows Server 2025 runner](https://github.com/Aero123421/tidal-kit/actions/runs/49320317437/job/151761530516) tested Rust MSVC and Go cgo clients in both link modes. It also built the Rust and Go starters offline and compared their snapshots. See the [SDK checks for all four targets](VALIDATION.md).

## Select the native library

Generated apps and standalone dependencies select their local static archives. For the original bindings in a checkout or full SDK, these rules apply.

- Rust prefers a complete native build in `zig-out/lib`, then `dist/<platform>/lib`. Cross-builds skip `zig-out`. The `TIDAL_LIB_DIR` override always takes priority, including for generated apps.
- Go searches `zig-out/lib` before the target SDK on Linux and macOS. On Windows it prefers `dist/windows-x64/lib`. For a fresh Windows source build, run `$env:CGO_LDFLAGS = '"-L' + (Resolve-Path ./zig-out/lib).Path + '"'` from the SDK root and rebuild with `-a`.

For a Go cross-build, explicitly set `CGO_CFLAGS` and `CGO_LDFLAGS` to the target SDK as shown below. This avoids selecting an existing host build in `zig-out`. Also set `GOOS`, `GOARCH`, `CGO_ENABLED=1` and a target C compiler. Keep the header, binding and library at the same version. If you copy only a binding without its native files, set the relevant paths in your build shell. From the SDK root, substitute the directory for your target.

```sh
prefix="$PWD/dist/linux-x64"
# Rust
export TIDAL_LIB_DIR="$prefix/lib"
# Go, including paths containing spaces
export CGO_CFLAGS="\"-I$prefix/include\""
export CGO_LDFLAGS="\"-L$prefix/lib\""
```

For example, cross-compile the Go picker from a Linux x86-64 checkout with Zig 0.14.1 and the packaged Linux ARM64 SDK. Run the command from the SDK root. The resulting binary requires an ARM64 environment.

```sh
prefix="$PWD/dist/linux-arm64"
(cd bindings/go && CGO_ENABLED=1 GOOS=linux GOARCH=arm64 \
  CC="zig cc -target aarch64-linux-gnu" \
  CGO_CFLAGS="\"-I$prefix/include\"" CGO_LDFLAGS="\"-L$prefix/lib\"" \
  go build -tags tidal_static -o ../../picker-arm64 ./cmd/choose)
```

### Shared linking

With the original full SDK binding, shared linking is the default when you omit the Rust `static` feature or Go `tidal_static` tag. Provide the shared library at runtime. To test a Linux source build, start in a fresh shell at the repository root and run the test command for your language.

```sh
zig build native -Doptimize=ReleaseSafe
export TIDAL_LIB_DIR="$PWD/zig-out/lib"
export LD_LIBRARY_PATH="$TIDAL_LIB_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
cargo test --manifest-path bindings/rust/Cargo.toml --locked --offline
(cd bindings/go && CGO_ENABLED=1 go test -count=1 ./...)
```

For the full Linux x86-64 SDK ZIP, skip Zig and use `$PWD/dist/linux-x64/lib` instead. On macOS use `DYLD_LIBRARY_PATH`. On Windows, Rust and Go link against the import library `lib/tidal.lib`. Copy `bin/tidal.dll` beside the executable. For the pixel renderer, also use `lib/tidal_pixels.lib` and `bin/tidal_pixels.dll`. The static archives use different names.

For a source build with both shared libraries run `zig build native pixels -Doptimize=ReleaseSafe`. Use Rust’s `pixels` feature or Go’s `tidal_pixels` tag and make both libraries available to the loader. See the [Rust](../bindings/rust/README.md) and [Go](../bindings/go/README.md) guides for details.

## Offline release checks

From the SDK root on Linux x86-64, verify Cargo packaging and both install paths.

```sh
TIDAL_LIB_DIR="$PWD/dist/linux-x64/lib" cargo package --manifest-path bindings/rust/Cargo.toml --locked --offline --features static
python3 tests/install_native.py
python3 -I tests/native_library.py
```

For a source build, use `$PWD/zig-out/lib` and pass `--prefix zig-out` to `tests/install_native.py`. The [library test](../tests/native_library.py) uses the matching SDK archive or falls back to `zig-out`. It moves both dependencies, removes its SDK copy and builds Go in vendor mode after removing the original module. Use `--allow-dirty` on `cargo package` only when deliberately testing uncommitted changes. The install test builds five client binaries using local paths, a vendored Cargo package, a temporary Go file proxy and Go vendor mode. It checks the packaged notices, deletes the temporary SDK and runs the binaries with an empty environment.

These checks stay local. The SDK crate sets `publish = false`. For registry distribution, [stage the standalone packages](REGISTRY-NATIVE.md#stage-the-release). The Go tag `bindings/go/v2.1.0` belongs on the separate distribution commit containing the bundled libraries. The SDK tag `v2.1.0` stays on the source commit.
