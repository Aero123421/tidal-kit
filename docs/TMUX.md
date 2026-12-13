# Testing the examples in tmux

Run from the source tree on Linux with Zig 0.14.1, Python 3.9+, Git, tmux, a C.UTF-8 locale and `stty`.
The test uses a temporary home and a private Unix socket for each case. It starts a detached tmux server with an empty configuration, drives its pane through tmux clients and stops that server on exit. A graphical terminal is unnecessary.

```sh
zig build apps -j1
python3 tests/tmux.py
```

Pass `--bin /path/to/bin` to check a different set of Zig executables. To include Rust and Go, install their toolchains and a C compiler for cgo, then run the following after building the Zig apps.

```sh
zig build native -j1
export TIDAL_LIB_DIR="$PWD/zig-out/lib"
export LD_LIBRARY_PATH="$TIDAL_LIB_DIR"
export CARGO_TARGET_DIR="$PWD/zig-out/rust"
cargo build --offline --manifest-path bindings/rust/Cargo.toml --example projects --example choose
(cd bindings/go && go build -o ../../zig-out/bin/go-projects ./cmd/projects &&
  go build -o ../../zig-out/bin/go-choose ./cmd/choose)
python3 tests/tmux.py \
  --native-projects "$CARGO_TARGET_DIR/debug/examples/projects" \
  --native-projects zig-out/bin/go-projects \
  --native-choose "$CARGO_TARGET_DIR/debug/examples/choose" \
  --native-choose zig-out/bin/go-choose
```

## What the checks establish

- Zig Projects and stream must repaint the entire captured pane after a rapid 86×22 → 10×5 → 86×22 resize. This reproduces a case where polling sees identical initial and final sizes even though the terminal discarded most rows. The standalone apps use SIGWINCH to request a repaint. Embedded applications keep control of their signal handlers.
- Zig Projects filters for `日本`, opens the confirmation dialog, shrinks to 24×7, returns to 30×14 and processes a burst of size changes. The dialog must still refer to the Japanese guide and confirmation must update its status.
- Rust and Go Projects show the Japanese guide's details after filtering and print its name after Enter.
- Each `choose` example reads a pipe inside shell command substitution. The inline picker stays on the main screen. Selecting the matching line preserves surrounding spaces, Escape returns an empty value and the picker clears its rows on exit.
- Zig `stream` produces exact counts under command substitution. With terminal output it displays the same piped data, including the final unterminated line, reaches EOF and accepts Q.
- [Git review](GIT-REVIEW.md) compares the captured pane with `--snapshot` at nine sizes and checks the file map over five more size changes. These include the split threshold of 72 columns and the sidebar threshold of 100. Keyboard input tests Unicode paths, a search during file loading, selection recovery and a reload after an external edit. The test checks the final Git index and sends no focus events to force repaints.
- The harness checks tmux's captured styles under `NO_COLOR=1`, compares `stty -g` before and after each case and checks that the main screen and visible cursor return with mouse reporting off.

These checks exercise tmux's terminal parser and decoded UTF-8 input. Desktop IME composition, font rendering, SSH transport and long-running sessions require separate verification.
