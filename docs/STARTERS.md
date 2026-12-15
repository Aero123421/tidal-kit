# Create an offline starter app

[日本語](STARTERS.ja.md) · [One launcher for seven languages](PROJECT-CLI.md) · [Check your setup](DOCTOR.md) · [Test without a terminal](TEST-SCREEN.md) · [Search offline](MANUAL.md)

Choose one example. Run its commands from the SDK root in a POSIX shell. Each generator needs a **new directory** under an existing parent. The generated README explains how to run and edit the app.

| Build | Start here | Edit |
| --- | --- | --- |
| A searchable project queue | [Zig](#build-a-project-review-app-with-zig) | `main.zig` |
| A file viewer or color picker | [JavaScript or TypeScript](#start-with-javascript-or-typescript) | `main.js` or `main.mts` |
| A counter, print queue or draft editor | [C or Python](#start-with-c-or-python) | `counter.c`, `queue.c`, `counter.py` or `snippets.py` |
| A project picker that prints a selection | [Rust or Go](#start-with-rust-or-go) | `src/main.rs` or `main.go` |

## Build a project review app with Zig

Use **Zig 0.14.1** in a source checkout, the full SDK ZIP or the [Zig-only archive](../starter/README.md). For Zig 0.17.1, see the [native adapter](../bindings/zig17/README.md).

```sh
zig build new -- my-app --template projects
(cd my-app && zig build test && zig build run -- --snapshot 60 17)
```

In `my-app`, run `zig build run`. Type `invoice` to find **Invoice export**. Press Enter to review it, then Enter again to mark it complete. The action changes to **Reopen**. Esc clears the filter. Ctrl+Q quits and discards changes.

Try resizing below 60 columns. Details move below the list. At 36 × 8 you can still read the next task and open the confirmation dialog. [Watch the replay](tour.svg) or export a [static view](projects.svg) with `zig build run -- --svg 84 20 > preview.svg`.

### Make your first change

1. In `main.zig`, find **Invoice export** in the `projects` array. Change `.percent` from `50` to `75`.
2. Run `zig build test`. The filter test still expects `In progress  50%`.
3. Change both matching assertions to `In progress  75%`. Run `zig build test install` to check both layouts and install the executable in `zig-out/bin/`.

When adapting [Projects](../examples/projects.zig), keep the names and picker storage alive. Use `self.search.selected()` for the preview. In `Projects.dispatch`, `self.search.confirmable()` gives the original array index when the selection is safe to act on. It can return `null` after a rejected paste or a click on stale results.

If you move the theme into `theme.zig`, add `"theme.zig"` to `.paths` in the generated `build.zig.zon`. List a directory such as `"src"` once to include all its files. A local build can use unlisted files, but `zig fetch` omits them.

### Use a read-only SDK

If the SDK is installed in a shared directory, put Zig's local cache and
the new project in your own workspace. Run this from the SDK root with an
unused project name.

```sh
zig build --cache-dir "$HOME/.cache/tidal-new" new -- "$HOME/my-app" --template projects
cd "$HOME/my-app"
zig build test
```

The generator uses your normal file creation permissions for `main.zig`
and the local copy of Tidal. You can edit the app without modifying the SDK.
If the generator reports an unreadable source or a symbolic link in the
source list, restore the file from the archive and retry with the same
project name. These checks run before the generator creates the directory.

### Choose another Zig template

| From the SDK root | What to try |
| --- | --- |
| `zig build new -- my-counter` | [Counter](../starter/main.zig) is the default. Enter or a left click increments it. Esc quits. |
| `zig build new -- queue --template jobs` | In [Jobs](JOBS.md), press End to reach the last of 100,000 rows. Enter prints its ID. |
| `zig build new -- notes --template compose` | In [Compose](TEXTAREA.md), Enter inserts a line, Ctrl+S prints the draft and Esc cancels. |
| `zig build new -- --help` | List the templates and syntax. |

Keep `vendor/tidal` with the app. To upgrade, replace it with a compatible unpacked Zig SDK with `build.zig` at its root and rerun `zig build test install`. Change `app_name` in the generated [build script](../starter/build.zig) to rename the executable.

In the generated Jobs directory, run this in a foreground terminal on Linux or macOS. Enter prints the selected ID. Esc leaves the variable empty.

```sh
zig build install
if picked=$(printf 'ci.84\tBuild\tready\n' | ./zig-out/bin/jobs --tsv) && [ -n "$picked" ]; then
    printf 'Picked %s\n' "$picked"
fi
```

Use the explicit path because Bash has a built-in `jobs` command. To run the picker by name on `PATH`, set `app_name` in `build.zig` to `"pick-ci"` and run `zig build install` again. Check the new name with `./zig-out/bin/pick-ci --help`.

## Start with JavaScript or TypeScript

Use Node.js 20+ and npm in the full SDK or a checkout containing both Wasm files in `bindings/js`. The generator copies the package into `vendor/tidal-kit`. Keep that directory and the generated `.gitignore` in version control.

### JavaScript file viewer

```sh
node bindings/js/cli.js init my-viewer
(cd my-viewer && npm install --offline --ignore-scripts --no-audit --no-fund && npm test)
```

Run `npm start` in `my-viewer` to inspect the `dashboard` template’s source, or `node main.js FILE` to open a local file up to 4 GiB. Press End to jump to the last row, ? for help and q to quit.

Try a resize in the current checkout. At 24 columns by 6 rows, press Home and then ↓ to select the row at `00000004`. Widen the terminal to 80 columns. That byte now belongs to the row at `00000000`. Shrink back to 24 columns and the marker returns to `00000004`. The list only reads the rows on screen. To try a light background, add `preset: "paper"` beside `name: basename(path)` in `main.js`.

For a different starter, add `--pixels` (drawing), `--agent` (screenshot review), `--session` (transcript) or `--embed` (image notes) after the new directory name.

### TypeScript color picker

The `palette` template needs Node.js 22.18+ with type stripping enabled or Node.js 20+ with TypeScript 5.5+ available as `tsc` on PATH.

```sh
node bindings/js/cli.js init my-palette --typescript
(cd my-palette && npm install --offline --ignore-scripts --no-audit --no-fund && npm test)
```

Run `npm start` in `my-palette`. Type `coral` and press Enter to print `#ff8866`. Esc cancels. For existing apps, see the [Node package](../bindings/js/README.md), [React](../bindings/react/README.md) or [Solid](../bindings/solid/README.md).

## Choose the native SDK

For **C, Python, Rust and Go**, the following examples use Python 3.9+ and the full SDK ZIP. The generator checks `dist/<target>` first. It tries `zig-out` only when the host’s core library is missing from `dist/`. On Windows, use `python` and follow the [setup check](DOCTOR.md) for compiler and shell commands.

**Building from source?** Use Zig 0.14.1. Run `zig build native-static -Doptimize=ReleaseSafe` for C, Rust or Go, or `zig build native pixels -Doptimize=ReleaseSafe` for Python. Add `--prefix zig-out` to both the check and the generator to select your build even if `dist/` contains an older SDK.

For an existing project, run `tools/new.py` with `--library` in place of `--template NAME`. To prepare files for another platform, supply the matching SDK and use `--target` with `linux-x64`, `linux-arm64`, `macos-arm64` or `windows-x64`. Build and test on that platform.

## Edit a draft in Python

Run these commands from the extracted SDK. For a source build, [choose the native SDK](#choose-the-native-sdk) first.

```sh
python3 tools/doctor.py python --template snippets
python3 tools/new.py python my-notes --template snippets
(cd my-notes && python3 -m unittest test_snippets && python3 snippets.py --snapshot)
```

Run `python3 my-notes/snippets.py` in a terminal. Type `meeting` and press Enter to insert the meeting notes. If you see **No matches**, press Ctrl+U to reset the filter. **Clear** asks to erase the draft. Edit the draft, then press Ctrl+S to restore the terminal and print your text. Esc cancels.

## Start with C or Python

Choose either counter. C needs a C11 compiler and linker. Python needs a 64-bit interpreter with `ctypes`. For a source checkout, follow the [local build instructions](#choose-the-native-sdk).

```sh
python3 tools/doctor.py c --template counter
python3 tools/new.py c my-c-app
(cd my-c-app && cc -std=c11 -Wall -Wextra -Isdk/include counter.c sdk/lib/libtidal_static.a -o counter && ./counter --snapshot)
```

```sh
python3 tools/doctor.py python --template counter
python3 tools/new.py python my-python-app
(cd my-python-app && python3 -m unittest test_counter && python3 counter.py --snapshot)
```

Run `./counter` or `python3 counter.py` in the app directory. Enter or a left click increments the count. Esc quits. Keep `sdk/` for C or `tidal/` for Python, including the generated `.gitignore` files.

For multiple controls, add `--template queue` for the [C print queue](C.md) or `--template snippets` for the [Python draft editor](../bindings/python/README.md#generate-a-local-app).

## Start with Rust or Go

Choose Rust 1.74+ with Cargo and a linker or Go 1.20+ with cgo and a C compiler. See the [local build instructions](#choose-the-native-sdk) for a source checkout or the [PowerShell instructions](INSTALL-NATIVE.md#generate-a-movable-app) for Windows x64.

```sh
python3 tools/doctor.py rust --template projects
python3 tools/new.py rust rust-queue --template projects
(cd rust-queue && cargo test --offline && cargo run --offline -- --snapshot)
```

```sh
export CGO_ENABLED=1
python3 tools/doctor.py go --template projects
python3 tools/new.py go go-queue --template projects
(cd go-queue && GOWORK=off go test ./... && GOWORK=off go run . --snapshot)
```

Run `cargo run --offline` or `GOWORK=off go run .` in the app directory. Type `release` and press Enter to print the selection. To review it first, click **Review** or press Tab then Enter. Esc closes the dialog.

Both generators also offer `counter` (default), `jobs` and `compose`. Keep `sdk/` with the app. To use a separate package, see [native installation](INSTALL-NATIVE.md#choose-a-package).

### Try a starter inside a parent workspace

- **Rust.** The generated app has an empty `[workspace]` table. Add this line at the end of the app’s `Cargo.toml` if the v2.0.0 starter lacks it. If a parent uses `members = ["tools/*"]` and your app lives at `tools/queue`, add `"tools/queue"` to the parent’s `workspace.exclude` list to keep both workspaces independent. To join the parent, remove the app’s `[workspace]` line and ensure the parent’s `workspace.members` includes the app.
- **Go.** The commands above set `GOWORK=off` for one process at a time. The Windows commands in this checkout use a child `cmd.exe` for the same reason. To join a parent workspace, run `go work use ./go-queue` at the workspace root, adjusting the path to the app. Then use plain `go test ./...` and `go run .` in the app. If two modules replace Tidal Kit with different SDK paths, choose one directory using `replace` in the parent `go.work` or keep using `GOWORK=off`.
