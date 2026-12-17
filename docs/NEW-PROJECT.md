# Create your first project

Use the launcher in the full SDK or checkout with Python 3.9 or newer. Run these commands from its root. On Windows, replace `./tidal` with `python tidal`. Choose a new directory under an existing parent.

## Try the wizard

For a file viewer, install Node.js 20 or newer with npm. Check that the launcher can find them, then start setup.

```sh
./tidal doctor js
./tidal new my-app
```

1. At **Language**, type `js` and press Enter.
2. At **Template**, press Enter to accept `dashboard`. Setup installs the local JavaScript package offline.
3. Open `my-app/main.js`. Look for `createViewer` to see how the app opens a file.

Each menu accepts a name or number. Type `q` and press Enter at either prompt to cancel before setup writes files. The menus use plain lines with no cursor movement.

```sh
./tidal test my-app
./tidal inspect my-app
./tidal run my-app -- README.md
```

The viewer opens the generated project's README. Press End to see the last row, then **q** to quit. To see changes as you save, run `./tidal dev my-app`. Press Ctrl+C to stop it.

A current full SDK ships four ready-to-copy Zig starters. Creating one needs Python alone. Testing, previewing or compiling it requires Zig 0.14.1. In a source checkout, project creation also uses Zig. The SDK builder compares each bundled dependency against the canonical Zig source package.

## Skip the prompts

Run `./tidal list` for every template or `./tidal list --json` for scripts. These examples use the default for each language.

| Language | Command | First file to edit |
| --- | --- | --- |
| Zig | `./tidal new desk --language zig` | `desk/main.zig` |
| Rust | `./tidal new inbox --language rust` | `inbox/src/main.rs` |
| Go | `./tidal new board --language go` | `board/main.go` |
| C | `./tidal new clicks --language c` | `clicks/counter.c` |
| Python | `./tidal new tally --language python` | `tally/counter.py` |
| JavaScript | `./tidal new viewer --language js` | `viewer/main.js` |
| TypeScript | `./tidal new colors --language ts` | `colors/main.mts` |

For a specific template, use `./tidal new "my notes" --language python --template snippets`. The language-first form `./tidal new python "my notes" --template snippets` does the same thing. Use either form when standard input or standard error is redirected. Setup never reads answers from a pipe.

Run `./tidal doctor python --template snippets` to check prerequisites for that project. If you have a matching native build, add `--prefix /path/to/build` to both `doctor` and `new` for C, Go, Python or Rust. In the wizard, `--prefix` and `--template` narrow the language menu to compatible choices.

With a full SDK built from this checkout, `./tidal new go board --portable` or `./tidal new rust inbox --portable` includes a static dependency for all four supported targets. The resulting project can move between developers on those systems. Build on the destination or use the portable Go project to cross-compile for Linux or Windows with Zig 0.14.1. To share a finished app, follow the [distribution guide](DISTRIBUTION.md).

See [setup checks](DOCTOR.md) for toolchains, [starter examples](STARTERS.md) for each template and [project commands](PROJECT-CLI.md) for testing and previews.
