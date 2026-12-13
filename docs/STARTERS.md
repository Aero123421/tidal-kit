# Build a project review app with Zig

For Rust or Go, use the [native starter commands](#start-with-rust-or-go). For Zig, start in the root of a Tidal Kit checkout or unpacked Zig SDK with Zig 0.14.1. The generator and the app work offline.

```sh
zig build new -- my-app --template projects
cd my-app
zig build run
```

Type `invoice` to find **Invoice export**. Press Enter to review it, then Enter to mark it complete. The progress bar fills and the action changes to **Reopen**. Press Esc to clear the filter and use the arrow keys to move. Narrow the terminal to see the details move below the list. Uppercase Q quits. The sample keeps changes in memory until you exit.

Select a project to see its owner, completion percentage, next step and daily edits over the past week. Below 60 columns the details move under the list and the chart gives way to the next step when space is tight. The queue and review actions still work from the keyboard.

[Watch the replay](tour.svg) recorded from the [Projects app](../examples/projects.zig) at 84 × 20 cells, or open the [static view](projects.svg).

For CI or a shell without a terminal, run `zig build test install` in the app directory. This runs the screen tests and installs `zig-out/bin/projects` (`projects.exe` on Windows).

## Make your first change

The generated `README.md` lists the controls, build commands and local SDK links. Open `main.zig`. It's a copy of [the projects example](../examples/projects.zig), including the tests. You can leave `vendor/tidal` alone.

1. Find **Invoice export** in the `projects` array. Change its `.percent` from `50` to `75`.
2. Run `zig build test`. The test that filters for `invoice` still expects `In progress  50%`.
3. Update both matching assertions to `In progress  75%` and run the tests again. They check the wide and narrow layouts without opening a terminal.

To connect your own data, start with the fields of `Project`. The picker borrows the names, so keep them and the picker storage alive for the full run. Even after filtering, `self.search.selected()` returns the original array index. Use that index in `Projects.event` when the user confirms an action. Keep the display logic in `Projects.draw`, which may run again on resize. If you change the sample records, update tests that rely on their order, names or count.

The generated Projects app can also write a text grid or static SVG. Run `zig build run -- --snapshot 60 17` or `zig build run -- --svg 84 20 > preview.svg`. These commands do not take over the terminal.

## Choose a starting point

Run these commands from the SDK root.

| Command | Result |
| --- | --- |
| `zig build projects` | Preview the queue without generating an app |
| `zig build new -- --template projects "Review Queue"` | Generate the queue in a directory with spaces |
| `zig build new -- my-counter` | Generate a [small counter](../starter/main.zig) with one screen test |
| `zig build new -- queue --template jobs` | Generate a [100,000-record job picker](JOBS.md) |
| `zig build new -- notes --template compose` | Generate a [multiline editor](TEXTAREA.md) |
| `zig build new -- --help` | List the templates and syntax |

The counter also accepts `--template counter`. Press Enter or left click to increment it and Esc to quit. Its executable is `counter`. All four starters use the template name for the binary, independent of the directory name. Change `app_name` in the generated `build.zig` to rename it.

Choose a fresh directory under an existing parent. The generator rejects existing destinations, even empty directories. Prefix a name starting with a dash with `./`. A write failure can leave a partial directory.

## Start with multiline input

Run `zig build new -- notes --template compose` and switch to `notes`. Try `zig build run -- --snapshot` in CI or `zig build run` in a terminal. Enter inserts a line. Ctrl+S submits the text to stdout. Esc cancels. Use the [TextArea guide](TEXTAREA.md) to turn the example into part of a larger form.

## Move or update the app

Keep the whole generated directory together, including `vendor/tidal`. The manifest points to this relative path. The [build script](../starter/build.zig) imports the local `tidal` module into both the application and its tests. Commit the vendored sources and licenses along with your code. To upgrade, replace `vendor/tidal` with a compatible unpacked SDK containing `build.zig` at its root, then rerun `zig build test install`. Your edited `main.zig` stays separate.

## Start with Rust or Go

With the full SDK ZIP and Python 3.9+, choose your language at the SDK root. On Linux or macOS, try one of these sequences.

```sh
python3 tools/doctor.py rust --template projects
python3 tools/new.py rust rust-queue --template projects
(cd rust-queue && cargo test --offline && cargo run --offline -- --snapshot)
```

```sh
export CGO_ENABLED=1
python3 tools/doctor.py go --template projects
python3 tools/new.py go go-queue --template projects
(cd go-queue && go test ./... && go run . --snapshot)
```

On Windows x64, follow the [PowerShell instructions](INSTALL-NATIVE.md#generate-a-movable-app) for Rust MSVC or Go with cgo. For a source checkout, the [setup check](DOCTOR.md) prints the Zig command if the native archives need building.

To run interactively, use `cargo run --offline` or `go run .` inside the generated app. Type `release` to preview a project. Enter prints the selection. To review it first, click **Review** or press Tab then Enter. Esc closes the dialog and restores focus.

Edit `src/main.rs` or `main.go` and keep the local `sdk/` directory with your app. It contains the core and optional pixel libraries for one target. To add Tidal to an existing project, use a [standalone package or the library generator](INSTALL-NATIVE.md#choose-a-package).
