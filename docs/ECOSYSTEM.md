# Choosing a terminal workflow

Start with what the application must own. A shell pipeline needs an output contract. An interactive service also needs a way to stop work, handle late results and test what the operator sees. The examples below draw on upstream documentation pinned to specific revisions. They describe programming models. Only the separate [cell buffer comparison](COMPARISON.md) measures performance.

## Embed a screen in a Zig program

[libvaxis at b8dcc6f](https://github.com/rockorager/libvaxis/blob/b8dcc6fd55d718569392216b16e4ede01ab2b8c1/README.md) documents two entry points. A host can run its own loop and control individual cells, or let `vxfw` handle the loop, focus and mouse routing. That revision targets Zig 0.17.1. Check compiler compatibility before choosing a codebase to embed.

Tidal’s [starter](../starter/main.zig) targets Zig 0.14.1. The application owns the model, returns a redraw decision from an input handler and draws into a borrowed canvas. The [generated project](STARTERS.md) includes a local SDK. That makes offline builds straightforward and leaves the application responsible for updating its copy. If an existing process already controls the terminal, review [the renderer](../src/renderer.zig) and decide who handles input and terminal restoration before starting another event loop.

## Choose an item

For a shell workflow, [fzf at 6307f4d](https://github.com/junegunn/fzf/blob/6307f4dd36e7dcc942df3e51749c198259a2c9c7/man/man1/fzf.1) can consume and emit NUL-delimited records with `--read0` and `--print0`. This preserves newlines in file names. Its filter mode works without a prompt, and the exit status distinguishes no match from an error.

For an in-process Go list, [Bubbles at e209d47](https://github.com/charmbracelet/bubbles/blob/e209d47ae15d0c36428dbcff20cd39c95d018267/README.md#list) bundles fuzzy filtering, help and pagination. For a fixed Zig list, [Tidal Picker](../src/picker.zig) borrows labels and caller-provided storage, scans for substrings with [simple Unicode case folding](TEXT-SEARCH.md) and returns the original index. Use that index to find the host record even if two labels look identical. A CLI embedding Picker must define its own output format and cancellation policy. [Choose](TERMINAL.md) treats LF as a record separator and writes a single selected line. [Compose](TEXTAREA.md) accepts multiple lines and preserves the final newline only when the author entered one. Both use the controlling terminal when stdout goes to a pipeline. For example, [Logs](../examples/logs.zig) emits summaries for every file when stdin or stdout is redirected.

## Keep input responsive during work

[Bubble Tea at 919993b](https://github.com/charmbracelet/bubbletea/blob/919993bda91e21f29e28b646d98bfac722ff72c4/tutorials/commands/README.md) runs commands asynchronously and delivers their result messages to the model. [Textual at 5e5b7ef](https://github.com/Textualize/textual/blob/5e5b7ef58b8c5572c13a3ff9027d756623661495/docs/guide/workers.md) provides worker lifetimes and cancellation. Its exclusive mode suits searches where only the latest request matters. Thread workers still need to check cancellation.

In Tidal, the host chooses the executor. [Logs](LOGS.md) gives its worker one replaceable request slot and one result slot. The UI wakes for a result, checks the request generation and releases stale data. Closing the request slot wakes the worker before shutdown. [Stream](STREAMING.md) pairs a bounded queue with a cancellable reader. It can stop even when a pipe is still open and no data arrives. A [waker](WORKERS.md) delivers worker notifications while unfocused in Zig, Rust and Go. Go also supports cancelling a blocked input wait with `RunContext`. The host still needs a timeout or cancellation mechanism for blocking I/O. For a remote search, one option is to tag each request with a generation number and discard stale replies. Test by delivering the newer reply first and checking that the older one cannot replace it.

## Decide what a test proves

[Ratatui at f711172](https://github.com/ratatui/ratatui/blob/f71117211185dc0116bbf69f1ae1fb3b2a6b0c0a/ratatui-core/src/backend/test.rs) distinguishes direct widget checks on a buffer from integration tests through its memory backend. [Textual’s Pilot](https://github.com/Textualize/textual/blob/5e5b7ef58b8c5572c13a3ff9027d756623661495/docs/guide/testing.md) lets a test press keys and click widgets in a running app.

With [Tidal’s test screen](../src/testing.zig), deliver a paste, resize the grid and advance the manual clock. Check the selected record and visible text together. A step returning `null` skipped drawing. A step returning zero output bytes drew a frame that required no changes on the wire. The [Zig, Rust and Go test screens](TEST-SCREEN.md) accept raw input bytes in arbitrary fragments and can replay a wake without starting an actual worker. Use a separate [terminal test](../tests/compose.py) to verify actual input modes, output and restoration.
