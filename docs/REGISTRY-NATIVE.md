# Rust and Go registry packages

These commands apply once the 2.1.0 crate and Go module tag are published. For local development before publication or on an offline machine, use [portable dependencies](PORTABLE-DEPS.md).

The packages include static Tidal libraries for Linux x64 and arm64, macOS 13+ arm64 and Windows x64. The build selects libraries for the target. No Zig installation, Tidal library path, shared Tidal runtime or build-time download is needed. Cross-compilation still requires a target toolchain.

## Rust

With Rust 1.74+ and a native linker (MSVC on Windows), run these commands in your app.

```sh
cargo add tidal-kit@2.1.0
cargo build
```

Import the crate as `tidal_kit`. For pixel drawing use `cargo add tidal-kit@2.1.0 --features pixels`. If you previously linked another SDK, unset `TIDAL_LIB_DIR` to use the bundled libraries.

## Go

With Go 1.20+, cgo enabled and a C compiler (MinGW-w64 x64 on Windows), run this in your application module.

```sh
go get github.com/Aero123421/tidal-kit/bindings/go/v2@v2.1.0
```

Import `"github.com/Aero123421/tidal-kit/bindings/go/v2"` as `tidal`. Run `go build ./...` or `go build -tags tidal_pixels ./...`. If you previously used a local copy, remove its `replace` directive. For vendored builds, regenerate with `go mod vendor` after adding the import or upgrading.

## Verify a release locally

From a clean release checkout with matching SDKs under `dist`, run the following on Linux or macOS. Both checks accept `--dist DIR` for an alternate SDK root.

```sh
python3 tests/portable_deps.py
python3 tests/registry_native.py
```

The first check matches selected archives to all four SDKs. The second runs Cargo's publish dry run against a temporary loopback registry and fetches the resulting crate by version. It compares the staged Go module to its Git tree and runs `go get` against a local file proxy. It builds and runs host clients with the registries offline, including a vendored Go client. Neither test creates commits, moves tags or publishes anything. These checks do not establish public registry availability.

## Stage the release

Use a fresh temporary directory outside the checkout. The generator validates the SDK headers, archive formats and exported symbols. Use the release's verified SDKs, since compatible symbols alone cannot prove binary provenance.

```sh
stage=$(mktemp -d)
python3 tools/registry_native.py rust "$stage/crate"
rev=$(git rev-parse HEAD)
tree=$(python3 tools/registry_native.py go "$stage/module" --go-tree "$rev")
git diff --stat "$rev" "$tree"
```

The checked-in Rust crate retains `publish = false`. Run `cargo publish --dry-run` from the staged crate directory to check against crates.io with registry access. The release workflow must publish from that same directory.

The Go module path ends in `/v2` and its `go.mod` lives at `bindings/go/go.mod`. The matching tag is **`bindings/go/v2.1.0`**. The root SDK tag `v2.1.0` stays on the source commit. The module tag points to a separate distribution commit whose parent is the source commit and whose tree is the ID printed by `--go-tree`. Only `bindings/go` changes. The tree contains the standalone library, bundled headers, archives and notices. SDK demos and tests stay on the source revision. The generator writes Git objects with a temporary index and leaves the checkout, branch and tags untouched.

For publication, the release workflow creates the distribution commit with `git commit-tree "$tree" -p "$rev" -m "Package Go module v2.1.0"` and tags that commit. Push just the module tag for this step. Keep the distribution commit off the main branch. Never retarget an existing Go release tag because Go proxies and checksum databases cache module contents by version.
