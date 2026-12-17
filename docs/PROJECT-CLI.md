# Edit a starter and check its screen

[日本語](PROJECT-CLI.ja.md) · [Starter sources](STARTERS.md) · [Test a sequence of inputs](TEST-SCREEN.md)

Run `./tidal` from this checkout with Python 3.9+ and the tools for your language. On Windows, use `python tidal`. The launcher is optional. Every project keeps its normal build files, local dependencies and instructions. The published v2.0.0 ZIP predates the launcher.

Use [`./tidal new my-app`](NEW-PROJECT.md) to choose a language and template in a terminal. For existing projects, run `./tidal vendor LANGUAGE PROJECT`. When your starter is ready, [build, package and verify it](DISTRIBUTION.md).

## Try a change

With Node.js 20+ and npm on PATH, create a file viewer. These commands use the local Wasm package and need no registry access.

```sh
./tidal doctor js
./tidal new js viewer
./tidal test viewer
./tidal inspect viewer
./tidal run viewer -- README.md
```

Add a test to the viewer as `selection.test.js` and run `./tidal test viewer`. The viewer checks its data source and runs Node’s test discovery. Python starters run `unittest discover`, so a new `test_selection.py` is picked up too. If a JS or TS project has moved, check the local installation before running the tests. The launcher refuses to use a parent project’s copy of Tidal Kit.

The viewer opens **its own** README because `run` switches to the project directory. Press **End** to see the last bytes and **q** to leave. Supply a file from elsewhere with an absolute path after `--`.

Now run `./tidal dev viewer` and open `viewer/main.js` in an editor. Find the call to `createViewer(stat.size,` and change `name: basename(path)` to `name: "Contents"`. Save. The preview opens the source itself, so both its name and byte count can change. Introduce a syntax error, then fix it. The next successful preview replaces the last good one. **Ctrl+C** stops the watcher.

`dev` builds and runs a fresh headless preview after a save. Selection, input and undo history start over. It watches source and common data files inside the app, skipping hidden directories, dependencies and build outputs. Redirecting its output writes a sequence of frames. If a pipe reader exits, the watcher stops on the next failed write. Use `run` to exercise real input and [test screens](TEST-SCREEN.md) to reproduce a particular interaction.

## Check a split pane

Run the same app at two widths. Try **End** in the interactive viewer to test scrolling separately.

```sh
./tidal inspect viewer --size 36 8
./tidal inspect viewer --size 96 24
./tidal dev viewer --fit
```

`--fit` follows the terminal as you drag its edge, leaving a line for the dimensions and stop key. A one-row terminal shows just the preview. A resize reuses the existing build. To compare the same layout on different machines, pass `--size COLS ROWS` to `inspect`, `bench` or `dev`. All templates support 1–256 columns and 1–128 rows. Below its usable size an app may display a resize instruction or a blank cell. These limits apply to the launcher preview.

## Choose a starting point

Use a fresh destination with an existing parent. Run commands at the checkout root or call the launcher by absolute path. The directory is optional for `test`, `inspect`, `dev`, `run` and `bench` when the current directory is a generated project. Only run these commands on projects you trust. They execute the project's code.

| Build | Start a project | Edit |
| --- | --- | --- |
| Zig | `./tidal new zig desk` | `desk/main.zig` |
| Rust | `./tidal new rust inbox --template jobs` | `inbox/src/main.rs` |
| Go | `./tidal new go draft --template compose` | `draft/main.go` |
| C | `./tidal new c print-jobs --template queue` | `print-jobs/queue.c` |
| Python | `./tidal new python notes --template snippets` | `notes/snippets.py` |
| JavaScript | `./tidal new js history --template session` | `history/main.js` |
| TypeScript | `./tidal new ts colors` | `colors/main.mts` |

`./tidal list` marks each language's default with an asterisk. `./tidal list --json` returns the same choices for tools. Run `./tidal doctor go` to check one environment. For the counter in Rust, Go or Zig, specify `--template counter`. The [starter guide](STARTERS.md) also covers the standalone generators and using the libraries in existing applications.

In a Git checkout, C, Rust, Go and Python use `zig-out`. With Zig on PATH, `new` runs an incremental native build to pick up changes after a branch switch. For a prebuilt host SDK, pass `--prefix /path/to/build` to both `doctor` and `new`. The native libraries, headers and bindings must match. See [setup checks](DOCTOR.md) for supported targets. A full SDK without a Git checkout uses the packaged host libraries when available.

For the TypeScript starter, run `./tidal doctor ts` first. Use Node.js 22.18+ with type stripping enabled, or Node.js 20+ with TypeScript 5.5+ on PATH as `tsc`. A compiler installed in the generated project also works for that project.

For JS and TS, `new` installs the vendored dependency offline, with lifecycle scripts disabled and npm workspaces turned off. To repeat the install after moving the directory, run `npm install --prefix . --workspaces=false --offline --ignore-scripts --no-audit --no-fund` inside it. The npm package also supplies a command named `tidal` with its own [Node development commands](../bindings/js/README.md). Use the explicit path `./tidal` for the project commands on this page.

## Preview your own data

Pass app arguments after `--` to `inspect`, `dev` or `bench`. Keep the launcher's options before `--`. The launcher adds `--preview` or `--snapshot` and the requested dimensions. Relative app paths start in the project, so this opens `viewer/README.md`.

```sh
./tidal inspect viewer --size 50 8 -- README.md
./tidal inspect notes --size 64 8 -- --filter meeting --theme light
./tidal bench draft --rounds 3 -- --wrap=prose
```

Use `./tidal dev viewer -- ../data/rows.csv` to follow a file outside the app. Pass the path as its own argument. The watcher notices regular files created or replaced after startup, and discards a preview if its inputs or terminal dimensions changed during rendering. To read an app’s help, use `./tidal run APP -- --help`. The preview commands reject `-h` and `--help` so a help page cannot count as a measured frame.

For an app that reads standard input, use `--stdin-file` with a regular file. Its path starts in the directory where you run the launcher. For example, try the Jobs starter with one tab-separated row.

```sh
./tidal new go queue --template jobs
printf '99\tCargo sample\tqueued\n' > jobs.tsv
./tidal inspect queue --stdin-file jobs.tsv -- --tsv
./tidal dev queue --stdin-file jobs.tsv -- --tsv
```

Each preview opens the file from the beginning, including every benchmark round. `dev` watches this file even outside the app. Keep it separate from redirected output and logs. Without `--stdin-file` the preview gets empty standard input. For keyboard and mouse events, use a [test screen](TEST-SCREEN.md).

## Catch a layout change in CI

```sh
./tidal inspect viewer > expected.txt
./tidal inspect viewer --check expected.txt
./tidal inspect viewer --json
./tidal bench viewer --rounds 20
```

- Save the first output once, review it and keep it in version control. Run only the check in CI. A difference prints a unified diff on stderr and exits with status 1. Spaces at the end of a row count. Output is UTF-8 with LF line endings and a final newline. The check accepts CRLF files.
- The JSON frame contains `language`, `entry`, `size`, `text` and the SHA-256 of the UTF-8 text. A null size uses the starter’s default. For colors or cell attributes use the [snapshot API](SNAPSHOTS.md).
- The benchmark builds once, runs one warm-up, then reports median and p95 wall time in milliseconds. Each timed launch includes starting a process, loading its runtime, writing and reading the preview, exiting and validating the text. TypeScript on older Node versions can run the compiler in each launch. A change in frame bytes stops the run. Use [performance checks](PERFORMANCE.en.md) to measure rendering or actual terminal startup separately.

The launcher recognizes the generated entry point and local SDK layout. After renaming the entry point, switching dependencies or adding multiple binary targets, use the language's build tool directly. The [integration test](../tests/project_commands.py) exercises creation, relocation, tests, snapshot comparison and timing.
