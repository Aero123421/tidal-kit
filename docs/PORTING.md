# Move a 1.x application to Tidal Kit 2.1

[日本語](MIGRATION.md) · [Changes](../CHANGELOG.md) · [Installation](INSTALL-NATIVE.md)

This guide compares 1.2.0 with [Tidal Kit 2.1.0](https://github.com/Aero123421/tidal-kit/releases/tag/v2.1.0). If you started on 1.0 or 1.1, also review the [1.2 changes](../CHANGELOG.md#120), especially image history and exhaustive TypeScript unions. Keep a working copy of the old dependency and capture a representative screen and your CLI’s stdout before upgrading.

## Replace the SDK

- **Zig** uses 0.14.1. Replace the contents of your vendored dependency with the [Zig SDK](../starter/README.md), keeping its license files. Preserve your application sources. `zig build new` creates a fresh project and refuses an existing directory.
- **Rust** needs Rust 1.74+ with Cargo and a native linker. **Go** needs Go 1.20+, cgo and a C compiler. The [static dependency generator](INSTALL-NATIVE.md#add-tidal-to-an-existing-cli) needs Python 3.9+. The full SDK includes native archives. From a checkout, build one with `zig build native-static -Doptimize=ReleaseSafe`.
- **Node.js** requires 20+. Update the core and any [React](../bindings/react/README.md) or [Solid](../bindings/solid/README.md) adapters together from `dist/npm` in the full ZIP. The adapters' core requirement moves from `^1.2.0` to `^2.0.0`. React stays at `~19.2.0` and Solid at `~1.9.0`. [Python](../bindings/python/README.md) wheels require Python 3.9+.

Linux x86-64 is the primary runtime target. Linux arm64, macOS arm64 and Windows x64 are previews. The [native SDK](INSTALL-NATIVE.md#platform-coverage) includes shared and static libraries for all four targets. Windows uses the [Rust MSVC toolchain](../bindings/rust/README.md#windows-x64-preview) or [Go with cgo](../bindings/go/README.md#windows-x64-preview).

## Update native dependencies

Both the grid and pixel interfaces retain **ABI 1**. Existing drawing signatures remain available. An older library may lack a function that a new binding needs. Replace the headers, runtime and bindings together. In the [compatibility baseline](../tests/compat.c), `API` marks functions shared with Wasm, including `tidal_textarea_create`. `NATIVE_API` marks native functions such as `tidal_pick_ex`, `tidal_app_open_ex` and `tidal_app_next_with_waker`. `INLINE_API` checks helpers compiled into the client. See the [ABI checks](COMPATIBILITY.md).

**Go** changed its module path. Replace `tidal.local/kit` in every import, `require` and `replace`. With a full SDK at `../tidal-kit`, add these entries to `go.mod`.

```go
require github.com/Aero123421/tidal-kit/bindings/go/v2 v2.1.0
replace github.com/Aero123421/tidal-kit/bindings/go/v2 => ../tidal-kit/bindings/go
```

Import `tidal "github.com/Aero123421/tidal-kit/bindings/go/v2"`. Keep the `/v2` suffix on the module path. A local directory still ends in `bindings/go`. If you use `go mod vendor`, follow the [vendoring steps](INSTALL-NATIVE.md#go-vendoring-with-a-sibling-sdk).

**Rust** keeps the package name `tidal-kit` and import `tidal_kit`. Update any 1.x version constraint. To link statically, use this entry under `[dependencies]` in the same sibling SDK layout.

```toml
tidal-kit = { path = "../tidal-kit/bindings/rust", features = ["static"] }
```

The standalone packages and newly generated `--library` dependencies select the bundled archive automatically. Full SDK bindings keep shared linking as their default. For static builds with those bindings, keep the Cargo feature or Go `-tags tidal_static` on every build and test. Unset any stale `TIDAL_LIB_DIR` in Rust. After replacing an archive, use `go build -a -tags tidal_static ./...` to force relinking.

You can keep owning terminal I/O with Rust `Tidal` or Go `Surface`. To adopt Rust `run` or Go `Run`, give that loop exclusive terminal ownership and remove your own raw-mode setup and input reader for the session.

## Replace an earlier 2.1.0 candidate

Two local SDKs can have the same version and different binaries. Extract the new ZIP to a fresh directory. These examples assume the app root is your current directory and the new SDK is at `../tidal-kit`.

**Python wheel.** In the app’s virtual environment, pip can report “already satisfied” for an older candidate. Reinstall from the new wheel directory and check an installed example.

```sh
python -m pip install --no-index --no-deps --force-reinstall --find-links=../tidal-kit/dist/wheels tidal-kit==2.1.0
python -I -m tidal.examples.counter --snapshot
```

**npm tarball.** A plain `npm install` can keep the old Wasm. Pass the new tarball explicitly and review the resulting lockfile. Include any matching adapter tarballs in the same command.

```sh
npm install --ignore-scripts --no-audit --no-fund ../tidal-kit/dist/npm/tidal-kit-2.1.0.tgz
```

**Vendored projects.** Keep your application files. Replace a generated Python app’s `tidal/` or a default Node starter’s `vendor/tidal-kit/` with the complete directory from a newly generated starter. For Rust or Go, [generate the dependency in a fresh directory](INSTALL-NATIVE.md#commit-and-update-the-dependency). Cargo can reuse an old binary if you [replace an archive in place and preserve its timestamp](INSTALL-NATIVE.md#switch-from-the-bundled-archive-to-a-local-build).

## Review Zig model methods and terminal handling

The `event`, `draw` and optional `animating` methods still work. In 2.0, `ui.run` detects a public `tickIntervalMs` by name. Rename an unrelated method with that name or implement both callbacks.

- `pub fn tickIntervalMs(self: *const Model) ?u32` returns the interval in milliseconds. Return `null` to pause. Zero is clamped to one millisecond.
- `pub fn onTick(self: *Model, frame: ui.app.Frame) ui.app.Action` updates state. Return `.redraw` when the visible result changes.

Move periodic polling out of `draw`. The first enabled tick runs before drawing. Ticks pause on blur, skip missed intervals and continue with reduced motion or `fps = 0`. See [Stream](STREAMING.md). For event-driven delivery see [Logs](LOGS.md) and [worker wakeups](WORKERS.md). For a manual inline renderer use `ui.terminal.viewport(&tty)` and `ui.terminal.present(&tty, &renderer)`. Honor the viewport’s invalidation flag even when the size stays the same.

## Check Unicode and text input

If you matched every `Wrap` variant in a previous candidate, include `.prose` in Zig and `Wrap::Prose` in Rust. [Prose wrapping](DOCUMENT.md#choose-a-line-break) is opt-in. The values of word, glyph and unwrapped editor modes are unchanged. Update the native library or Wasm file before selecting the new mode.

Display widths and editing steps can change even when the source spelling stays intact. These measurements use `ui.width` on the full string.

| Input | 1.2.0 columns | 2.0 columns |
| --- | ---: | ---: |
| `한` (U+1112 U+1161 U+11AB) | 4 | 2 |
| `👩🏻‍❤️‍💋‍👨🏾` | 5 | 2 |

Custom encoders that iterate `Glyph.extra` should replace `ui.unicode.unpack(token)` with `ui.unicode.expand(token)`. Stop at the first zero token and skip zero padding in each result. The older two-slot decoder yields U+FFFD for a three-scalar token. Size lookahead buffers with `ui.unicode.max_glyph_bytes`, which grew from 28 to 40. C clients can query `tidal_snapshot(ctx, NULL, 0)` for the exact byte count.

```zig
const ui = @import("tidal");
const expect = @import("std").testing.expect;

test "a joined emoji occupies one editing step" {
    const text = "👩🏻‍❤️‍💋‍👨🏾";
    const glyph = ui.unicode.next(text).?;
    try expect(glyph.len == text.len and glyph.width == 2);
    try expect(ui.unicode.expand(glyph.extra[0])[2] != 0);
}
```

[Text width](TEXT-WIDTH.md) describes the bounded glyph model. For custom focused text inputs, call `canvas.setTextCursor(x, y)` in cell coordinates when drawing the caret. Built-in fields and editors already request the [IME position](IME.md). Moving only the text cursor can produce ANSI output even when the visible characters stay the same. Keep `ui.widgets.Editor` for single-line editing. The new [TextArea](TEXTAREA.md) accepts a byte limit of 1 to 1,048,576. Route a complete bracketed paste to one owner and check for rejection before submitting.

If replacing a custom filter with [Picker](TEXT-SEARCH.md), test your expected matches. The default uses contiguous substrings and Unicode 17.0.0 simple case folding. `afé` matches `CAFÉ`. `STRASSE` misses `Straße`, and precomposed `é` differs from `e` plus U+0301. Duplicate labels retain their original order. Use the original item index for actions.

## Check focus when controls overlap

In the C, Rust, Go and Python focus routers, submit controls in paint order. A later rectangle, even a disabled one, blocks the cells it covers. A control needs at least one exposed cell to receive focus. Partly covered controls still report their entire clipped bounds. Use the router's hit test for a particular cell. If an overlay hides a drag owner completely, the router consumes the remaining drag and release. Honor the consumed flag even when there is no target.

In Node, a mounted modal keeps input inside its scope even when its layout shrinks to zero. Mount dialogs outside lazy row factories. A focusable virtual list now selects the painted row before activation. Use `pointer: false` if you handle those gestures yourself. For a searchable picker, `pointer: true` and a stable `id` allow row clicks while the query field keeps keyboard focus. Call `viewport.fit(count, viewport.rows)` after changing the records, including when the count stays the same.

## Recheck scripts and snapshots

Remove `zig build monitor` and `zig build momus` from scripts. Their demos and dedicated fixtures were removed. The reusable `ui.metrics`, `ui.virtual` and `ui.richtext` modules remain. New [Jobs](../examples/jobs.zig) accepts headerless UTF-8 TSV on stdin. The Node session command adds an optional pixel preview limit.

Run these previews from the SDK root without a terminal.

```sh
printf 'AZ5\t東京\tqueued\n' | zig build jobs -- --tsv --snapshot
node bindings/js/cli.js session --preview-max 640x480 --snapshot
```

Run your application tests, then compare wrapping, cursor placement and selected IDs with your saved results. Check cancellation with stdout redirected. In [Compose](TEXTAREA.md), Ctrl+S emits the draft without a trailing newline. Both cancellation and an empty submission produce zero bytes.
