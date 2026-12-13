# Install Tidal Kit 2.0 for Rust or Go

Use a local SDK for the unpublished 2.0.0 candidate. Static linking embeds the Tidal runtime in your executable, so you can deploy it without a separate Tidal shared library or loader path. The target still needs a compatible OS, CPU and system libraries.

## Add Tidal to an existing CLI

Keep one target’s static dependency with your source. Build and move your project without the full SDK or a Zig installation. Run the commands below **from the app root**. For offline builds, have any other dependencies available locally.

### Choose a package

- **Standalone archive.** Choose `rust` or `go` for your language and `linux-x64`, `linux-arm64` or `macos-arm64` for your target. These packages need no Python. The local [packaging step](../CONTRIBUTING.md) writes them beside the full SDK ZIP. Each contains the binding, header, static archive, notices and a README with a runnable example. Linux arm64 and macOS arm64 are [previews](VALIDATION.md).
- **Full SDK or source checkout.** Generate the same files with Python 3.9+ and `tools/new.py --library`. From a checkout, first run `zig build native-static -Doptimize=ReleaseSafe` at the SDK root. The examples assume the app and `tidal-kit` share a parent directory.

For a standalone archive, place the matching tarball and its `.sha256` file in the app root. Check the checksum against an independently trusted copy. For example, on Linux x86-64, use the following with `language=rust` or `language=go`.

```sh
language=rust
file=tidal-kit-$language-2.0.0-linux-x64.tar.gz
sha256sum -c "$file.sha256" &&
  mkdir -p third_party &&
  mkdir third_party/tidal &&
  tar -xzf "$file" --strip-components=1 -C third_party/tidal
```

On macOS arm64 change the target suffix and use `shasum -a 256 -c "$file.sha256"`. If you extracted an archive, skip the Python command below and go straight to the manifest for your language.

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

### Go local module

Use Go 1.20+, cgo and a C compiler. If starting from the full SDK or a checkout, generate the dependency first.

```sh
mkdir -p third_party
python3 ../tidal-kit/tools/new.py go third_party/tidal --library
```

Add the following lines to `go.mod`.

```go
require github.com/Aero123421/tidal-kit/bindings/go/v2 v2.0.0
replace github.com/Aero123421/tidal-kit/bindings/go/v2 => ./third_party/tidal
```

Import `github.com/Aero123421/tidal-kit/bindings/go/v2` as in the [picker example](../bindings/go/cmd/pick/main.go). Run `go test ./...` and `go build ./...`.

If you already use Go vendoring, run `go mod vendor` after adding the import. It copies both `tidal.h` and `libtidal_static.a` into the vendored package. You can build with `go build -mod=vendor ./...` without any SDK paths or extra cgo flags. Keep the generated module available for future vendor refreshes.

### Commit and update the dependency

Commit the directory including `libtidal_static.a`, `tidal.h`, `LICENSE` and `NOTICE`. Check that your repository’s ignore rules allow the archive in every copy you ship. Distribute the license and notices with the executable. Each dependency contains one target's native code. Use `--target linux-x64`, `--target linux-arm64` or `--target macos-arm64` with the full SDK to select a different target. You can also pass `--prefix` with the path to a matching local build.

To upgrade, generate the dependency from the new SDK in a fresh directory. For example, for Go run the following from your app root.

```sh
python3 ../tidal-kit/tools/new.py go third_party/tidal-next --library
```

For Rust use `rust` in place of `go`. Point your manifest to `third_party/tidal-next`, using the version and import path in its generated README. Rebuild and test before retiring the old copy. For Go, refresh `go mod vendor` if applicable. Keep `link.go` with the archive. It includes a digest so a change to the library also changes the Go build inputs. If you replace only the archive manually, run `go build -a ./...` to force a rebuild.

## Generate a movable app

Use Python 3.9+ at the SDK root and either Rust 1.74+ with Cargo and a native linker or Go 1.20+ with cgo and a C compiler. No Zig compiler is needed with the full SDK ZIP. From a checkout, build `zig build native-static -Doptimize=ReleaseSafe` first.

```sh
python3 tools/new.py rust queue --template projects
(cd queue && cargo test --offline && cargo run --offline -- --snapshot)

python3 tools/new.py go draft --template compose
(cd draft && CGO_ENABLED=1 go test ./... && CGO_ENABLED=1 go run . --snapshot)
```

Omit `-- --snapshot` on Rust or `--snapshot` on Go to run interactively. Both languages have the same four starting points.

| Template | Try it | The generated test checks |
| --- | --- | --- |
| `counter` (default) | Enter or click to count. Esc quits. | Enter changes the visible count. |
| `projects` | Search the list and press Enter. | A Japanese query updates the preview and selects the original record. |
| `jobs` | Press End to jump to the last of 100,000 jobs, then Enter. | The selection returns the expected ID. |
| `compose` | Type multiple lines, then Ctrl+S. Esc cancels. | Pasting a control key cannot submit the draft. |

Edit `src/main.rs` or `main.go`. Keep `sdk/` in your source tree. It includes the binding, header, notices and a single target's static library. Every generated project includes `skills/tidal-kit/SKILL.md`. Include `sdk/bindings/rust/libtidal_static.a` or `sdk/bindings/go/libtidal_static.a` in version control. The binding's `.gitignore` has an exception for the archive.

In a generated Go app, run `go mod vendor` and `go test -mod=vendor ./...` at the app root to test a vendored build. The header and archive travel with the module. Refresh the vendor directory when you upgrade.

There are no absolute SDK paths. You can rename or move the directory. Change the initial package name `tidal-app` in Cargo or module path `example.com/tidalapp` in Go to suit your project. The generator refuses existing destinations. The parent directory must exist. A write error can leave a partial directory.

By default the [generator](../tools/new.py) takes the host archive in `dist`, falling back to `zig-out` when absent. Add `--prefix zig-out` to insist on the local build. Use `--target linux-x64`, `--target linux-arm64` or `--target macos-arm64` to prepare sources for a different host. Only copy an archive built for that target. Build and test on a matching host. For a Rust MSVC app use the [Windows shared library](../bindings/rust/README.md). Unset `TIDAL_LIB_DIR` before building a generated Rust app if you used it for a different SDK.

### Build inside an existing workspace

The generated app is a standalone project. If you place it under a workspace, decide whether it should join that workspace.

- **Rust.** If Cargo reports that the package believes it is in a workspace, add the app’s relative path to `members` in the parent `[workspace]` table. To build independently, add it to that table’s `exclude` list instead. For an app at `tools/queue` relative to the workspace root, use `exclude = ["tools/queue"]` or append the path to the existing list.
- **Go.** If a parent `go.work` omits the app, run `go work use ./tools/draft` from the workspace root, adjusting the path. To build independently, run `GOWORK=off go test ./...` and `GOWORK=off go build .` from the app directory.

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
require github.com/Aero123421/tidal-kit/bindings/go/v2 v2.0.0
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

If you already built your app with the SDK archive in `dist`, creating `zig-out/lib/libtidal_static.a` with `zig build native-static -Doptimize=ReleaseSafe` can leave your app linked to the old archive. After running Zig at the SDK root, return to your app directory and run the command for your language.

```sh
# Rust — tell Cargo which archive directory to use
TIDAL_LIB_DIR="$PWD/../tidal-kit/zig-out/lib" cargo build --offline --release

# Go — force a rebuild even if the output file already exists
CGO_ENABLED=1 GOPROXY=off GOTOOLCHAIN=local go build -a -tags tidal_static -o my-app .
```

Cargo tracks `TIDAL_LIB_DIR` and the selected archive’s modification time. Replacing the archive in place while preserving an older timestamp can leave the old runtime linked. After such a replacement, run `cargo clean --offline -p tidal-kit` from your app directory, then repeat the build.

Go can reuse an existing executable when only the native library changes. Use `go test -a -count=1 -tags tidal_static ./...` to recheck tests after a switch.

## Platform coverage

| SDK directory | Native libraries | Candidate checks |
| --- | --- | --- |
| `dist/linux-x64` | Static and shared | Primary runtime target, including offline installs |
| `dist/linux-arm64` | Static and shared | [Selected checks under QEMU](ARM64.md), including shared Go tests |
| `dist/macos-arm64` | Static and shared | Cross-built preview |
| `dist/windows-x64` | Shared for Rust MSVC only | Cross-built preview |

## Select the native library

For a native static build, both bindings first look in the generated library directory, then in `zig-out/lib` and `dist/<platform>/lib`. Rust skips `zig-out` when the host and target differ. An explicit `TIDAL_LIB_DIR` takes priority in Rust. For a Go cross-build, explicitly set `CGO_CFLAGS` and `CGO_LDFLAGS` to the target SDK as shown below. This avoids selecting an existing host build in `zig-out`. Also set `GOOS`, `GOARCH`, `CGO_ENABLED=1` and a target C compiler. Keep the header, binding and library at the same version. If you copy only a binding without its native files, set the relevant paths in your build shell. From the SDK root, substitute the directory for your target.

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

For the full Linux x86-64 SDK ZIP, skip Zig and use `$PWD/dist/linux-x64/lib` instead. On macOS use `DYLD_LIBRARY_PATH`. On Windows, Rust links against `tidal.lib` and needs `tidal.dll` at runtime. See the [Rust](../bindings/rust/README.md) and [Go](../bindings/go/README.md) guides for details.

## Offline release checks

From the SDK root on Linux x86-64, verify Cargo packaging and both install paths.

```sh
TIDAL_LIB_DIR="$PWD/dist/linux-x64/lib" cargo package --manifest-path bindings/rust/Cargo.toml --locked --offline --features static
python3 tests/install_native.py
python3 -I tests/native_library.py
```

For a source build, use `$PWD/zig-out/lib` and pass `--prefix zig-out` to `tests/install_native.py`. The [library test](../tests/native_library.py) uses the matching SDK archive or falls back to `zig-out`. It moves both dependencies, removes its SDK copy and builds Go in vendor mode after removing the original module. Use `--allow-dirty` on `cargo package` only when deliberately testing uncommitted changes. The install test builds five client binaries using local paths, a vendored Cargo package, a temporary Go file proxy and Go vendor mode. It checks the packaged notices, deletes the temporary SDK and runs the binaries with an empty environment.

These checks stay local. The crate sets `publish = false`. A future Go module release would require a repository tag of `bindings/go/v2.0.0` on the release commit.
