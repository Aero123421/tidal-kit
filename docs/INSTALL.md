# Install Tidal Kit 2.1

[日本語](INSTALL.ja.md) · [CLI installers](CLI-INSTALL.md) · [API by language](API.en.md) · [Distribute an app](DISTRIBUTION.md)

**Try the framework without installing a compiler.** Use the [full SDK](https://github.com/Aero123421/tidal-kit/releases/tag/v2.1.0) for offline development, a global command or the 26 prebuilt apps. Choose the ZIP named `TidalKit-2.1.0.zip` with its checksum. GitHub's automatic source archives omit the prebuilt libraries. You can also [build the SDK from source](../CONTRIBUTING.md#rehearse-a-release).

[Download the ZIP](https://github.com/Aero123421/tidal-kit/releases/download/v2.1.0/TidalKit-2.1.0.zip) · [Checksum](https://github.com/Aero123421/tidal-kit/releases/download/v2.1.0/TidalKit-2.1.0.zip.sha256) · [Provenance](RELEASE-INTEGRITY.md)

The SHA-256 digest of `TidalKit-2.1.0.zip` is `d8018a04f4c035eee28930212336cb3747d582624a3f0c4a858e8633b896d968`.

[Try it in your browser](https://aero123421.github.io/tidal-kit/?lang=en). Draw a wave, compare two maps or search a patch. Choose **Offline copy** in the footer to save `playground.html` and run all three demos without a network connection.

## First project

Check the [download](RELEASE-INTEGRITY.md), extract the ZIP into a permanent location and run these commands from `tidal-kit`. This example uses Python 3.9+ for the launcher and Node.js 20+ with npm for the app. Windows users can substitute `python` for `python3`.

```sh
python3 tidal install-cli
```

If the installer prints a PATH command, run it in this shell. Move to your own writable workspace, outside the SDK. Keep the SDK at its original path.

```sh
tidal --version
tidal doctor js
tidal new js viewer
cd viewer
tidal test
tidal inspect --size 36 8
tidal package
tidal verify dist/viewer-node.zip
```

Run `tidal dev --fit`, edit `main.js` and save. Press Ctrl+C to return to the shell. Send the ZIP and checksum from `dist/`. The recipient needs Node.js 20+ to run `node main.js` inside the extracted folder. To pick a starter interactively, use `tidal new my-app` from your workspace. Prefer a project-local command? Skip installation and call `python3 /path/to/tidal-kit/tidal` instead of `tidal`.

## Install from release files without a registry

Download only the files you need from [v2.1.0](https://github.com/Aero123421/tidal-kit/releases/tag/v2.1.0) into an empty directory and [verify them](RELEASE-INTEGRITY.md). Run these commands from that directory.

**Node.js 20+** — Download the [core](https://github.com/Aero123421/tidal-kit/releases/download/v2.1.0/tidal-kit-2.1.0.tgz) and [initializer](https://github.com/Aero123421/tidal-kit/releases/download/v2.1.0/create-tidal-kit-2.1.0.tgz). These commands create and test a file viewer even when your npm cache is empty.

```sh
npm exec --offline --yes --ignore-scripts --package=./tidal-kit-2.1.0.tgz --package=./create-tidal-kit-2.1.0.tgz -- create-tidal-kit viewer --lang js
npm --prefix viewer test
```

Run `npm --prefix viewer start` in a terminal. Press **q** to quit.

**Python 3.9+** — Download the `.whl` for your OS and CPU. Activate a virtual environment, then let pip check that the wheel is compatible.

```sh
python -m pip install --no-index --only-binary=:all: --find-links . tidal-kit==2.1.0
```

## Add a dependency

Go users can install v2.1.0 directly with the command below. Other registries publish independently. **Use a registry command only once the linked index shows this version and the repository points to Aero123421/tidal-kit.** For a private build or an unavailable index, [vendor the dependency](DISTRIBUTION.md#add-the-framework-to-existing-code). The SDK command prints next steps and leaves your existing manifest alone.

| Language | After publication | From the SDK, in your existing project |
| --- | --- | --- |
| [Zig 0.14.1](EMBED.md) | `zig fetch --save https://github.com/Aero123421/tidal-kit/releases/download/v2.1.0/tidal-2.1.0.tar.gz` | `tidal vendor zig .` |
| [Rust 1.74+](https://crates.io/crates/tidal-kit/2.1.0) | `cargo add tidal-kit@=2.1.0` | `tidal vendor rust .` |
| [Go 1.20+ with cgo](https://pkg.go.dev/github.com/Aero123421/tidal-kit/bindings/go/v2@v2.1.0) | `go get github.com/Aero123421/tidal-kit/bindings/go/v2@v2.1.0` | `tidal vendor go .` |
| [Python 3.9+](https://pypi.org/project/tidal-kit/2.1.0/) | `python -m pip install --only-binary=:all: tidal-kit==2.1.0` in a virtual environment | `tidal vendor python .` |
| [JavaScript / TypeScript](https://www.npmjs.com/package/tidal-kit/v/2.1.0) | `npm install --save-exact tidal-kit@2.1.0` | `tidal vendor js .` or `tidal vendor ts .` |
| [C11 / C++](C-INSTALL.md) | Link `TidalKit::tidal` with CMake or use pkg-config | `tidal vendor c .` |

Once [the npm initializer](https://www.npmjs.com/package/create-tidal-kit/v/2.1.0) and the core are both available, `npm create tidal-kit@2.1.0` starts an interactive Node project without Python. The npm CLI covers JS and TS projects. Use the SDK launcher for seven-language commands such as `package` and `vendor`. If both commands are installed, check which one runs with `tidal --version`. The SDK prints `Tidal Kit SDK 2.1.0`.

The native packages target Linux x64 or ARM64 with glibc, Apple silicon on macOS 13+, and Windows x64. [Rust and Go](REGISTRY-NATIVE.md) bundle the Tidal libraries. Rust still needs a native linker and Go needs a C compiler. Check [platform support](VALIDATION.md) before shipping. For a Python installation error, see [wheel tags](WHEELS.md).
