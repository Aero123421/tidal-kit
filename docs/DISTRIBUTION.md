# From a Tidal project to a download

[日本語](DISTRIBUTION.ja.md) · [Project commands](PROJECT-CLI.md) · [Choose a starter](NEW-PROJECT.md)

Use the launcher from this checkout or a full SDK built from it. It needs Python 3.9+ and the [tools for your language](DOCTOR.md). On Windows use `python tidal` for `./tidal`. The published v2.0.0 ZIP predates this launcher. The npm CLI has [its own commands](../bindings/js/README.md).

## Ship a file viewer

From the SDK root, use Node.js 20+ and npm to make a viewer. The package installation runs offline. For an interactive choice of language and template, use `./tidal new viewer` instead of the first command.

```sh
./tidal new js viewer
./tidal test viewer
./tidal inspect viewer --size 36 8
./tidal build viewer
node viewer/dist/viewer-node/main.js --preview 36 8
./tidal package viewer
./tidal verify viewer/dist/viewer-node.zip
```

The two previews should match. Send `viewer-node.zip` and `viewer-node.zip.sha256` from `viewer/dist`. The recipient extracts the ZIP, enters `viewer-node` and runs `node main.js` to read the viewer's own source or `node main.js /path/to/file` to open another file. Press **End** to jump to the last page and **q** to exit. The recipient needs Node.js alone.

## What the recipient needs

| Starter | Output | Launch inside the extracted folder |
| --- | --- | --- |
| Zig, Rust, Go, C | Executable for one target, Tidal notices | `./my-app` on Unix or `.\my-app.exe` on Windows |
| Python | Entry script, typed binding, core and pixel libraries | Python 3.9+ on the matching target, e.g. `python3 snippets.py` |
| JavaScript | App source, runtime modules and Wasm | Node.js 20+, `node main.js` |
| TypeScript | Compiled app, launcher, runtime modules and Wasm | Node.js 20+, `node run.mjs` |

Native executables include Tidal statically. They still depend on compatible OS and system libraries. Keep the notices. Use an extractor that preserves the executable bit on Unix, such as `unzip`. Python needs no pip download. The Node bundles include real files in `node_modules`, so npm and the SDK can stay on the build machine.

New TypeScript projects compile on the builder with Node's built-in type stripping or TypeScript 5.5+ installed locally or on PATH. Type stripping skips type checking. Run `npm run typecheck` with TypeScript installed before shipping. Older launchers without a compiled entry keep `main.mts` and require Node.js 22.18+ with type stripping on the receiving end.

## Choose files and output paths

`build` creates a directory you can run in place. `package` builds again and creates a ZIP with one top-level directory and a sibling checksum. Both operate on trusted generated projects with their original layout. Both refuse to overwrite an output. Choose a fresh parent with `--out`, relative to your current working directory, or change the output name with `--name`.

```sh
./tidal package viewer --name reader --out builds/1.1 --include README.md --json
```

This creates `builds/1.1/reader-node.zip`. The JSON on stdout gives the output path, target, runtime, launch arguments and SHA-256. Compiler output goes to stderr. The enclosed `tidal-app.json` records the launch arguments relative to its directory and the SHA-256 of each payload file.

Only the generated runtime files and notices are selected automatically. Repeat `--include` for individual project-relative files such as `assets/icon.png`, a helper module or your own license. Directories, symbolic links, parent traversal, hidden files and conflicting names are rejected. Inspect the file list before sharing. Check your own sources and compiled-in data for credentials. Scripts remain readable. For extra npm runtime dependencies or a custom build graph, use your language's bundler.

## Build for another machine

The native target names are `linux-x64`, `linux-arm64`, `macos-arm64` and `windows-x64`. Check the destination's OS and runtime requirements before distributing a binary.

- Zig 0.14.1 can cross-compile a starter directly. Try `./tidal package picker --target linux-arm64` after `./tidal new zig picker`.
- C uses the host compiler by default. A different target uses Zig 0.14.1 as the cross-compiler and the target SDK. Python selects the matching native libraries. Both look under `dist/<target>` or accept `--prefix /path/to/target-sdk`. Use matching headers and Python bindings.
- For Rust or Go, share a project created with `./tidal new rust picker --portable` or `./tidal new go picker --portable` from a current full SDK. Without `--portable` it carries just one target. Build Rust executables on each destination platform.
- For a portable Go project, `./tidal package picker --target windows-x64` uses Zig 0.14.1 as the cgo cross-compiler. Linux x64 and ARM64 targets are also available. Cross-builds use the local Go toolchain and set GOOS, GOARCH, CGO_ENABLED and CC for the build process only. Build for macOS on an Apple Silicon Mac with the Apple SDK. For native builds, omit `--target` to use your regular C compiler.
- Node output uses the suffix `-node` and works across platforms. Omit `--target`.

A source checkout needs a [distribution build](../CONTRIBUTING.md#rehearse-a-release) for all-target dependencies. Test the extracted app on the destination before handing it to others. A successful cross-build cannot verify terminal input, rendering or cleanup there.

## Add the framework to existing code

Run `./tidal vendor LANGUAGE /path/to/project` from the SDK. This copies the dependency into the existing project, leaves its manifests untouched and prints the next commands to run from the project root. Use a fresh destination. An existing dependency is never replaced. `--json` returns the path and instructions for tools.

| Language | Local dependency | Next step |
| --- | --- | --- |
| `zig` | `third_party/tidal` | Add a local path in [build.zig.zon](EMBED.md) |
| `rust` | `third_party/tidal` | `cargo add --offline --path ./third_party/tidal` |
| `go` | `third_party/tidal` | Run the printed `go mod edit` command, import the binding, then refresh any vendor tree |
| `c` | `third_party/tidal` | Set `CMAKE_PREFIX_PATH` to that directory and link [TidalKit::tidal](C-INSTALL.md) |
| `python` | `tidal` beside the scripts | `from tidal import App, TestScreen` |
| `js`, `ts` | `third_party/tidal` | Run the printed offline npm install command |

For Rust or Go, add [`--portable`](PORTABLE-DEPS.md) to carry all four targets. For a specific native build use `--prefix`, or select a single target from the full SDK with `--target`. Keep the dependency's hidden Git rules so native archives and Wasm stay with the source. Check the parent project's ignore rules as well.

## Verify a download

Use a trusted copy of the SDK CLI. `./tidal verify FILE` compares a download with `FILE.sha256`. On Linux, `sha256sum -c FILE.sha256` in the download directory also works. A checksum shipped with the file detects accidental damage. Anyone able to replace both files can make them agree.

For a digest from an independent trusted source, use `./tidal verify FILE --sha256 "$DIGEST"`. This works without a sidecar. For a complete [release directory](RELEASE-INTEGRITY.md), the digest pins its `SHA256SUMS`. Verification reads bytes without opening the app.
