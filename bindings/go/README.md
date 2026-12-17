# Tidal Kit for Go

Use [`tidal.PickCLI`](#cancel-a-prompt-during-shutdown) to add a searchable prompt to a CLI. For a standalone command, implement `tidal.App` and use [`tidal.RunCLI`](#restore-the-terminal-on-shutdown). Go dependencies are limited to the standard library. The binding calls a native runtime through cgo.

Use Go 1.20+, `CGO_ENABLED=1` and a C compiler for your target. Keep the Go package, headers and native libraries from the same build. Before switching SDKs, remove paths to older copies from `CGO_CFLAGS` and `CGO_LDFLAGS`. An old `-L` path can override even a generated app’s bundled archive. Prebuilt packages cover Linux x86-64, a Linux ARM64 preview tested under QEMU and cross-built previews for macOS 13+ on ARM64 and Windows x64. The [v2.1.0 downloads](https://github.com/Aero123421/tidal-kit/releases/tag/v2.1.0) work without Zig. From a source checkout, build the static archive at the root with Zig 0.14.1 and `zig build native-static -Doptimize=ReleaseSafe`.

[Add a local module](#add-tidal-to-an-existing-module) · [Run the SDK examples](#explore-the-full-sdk) · [Find a task](#go-task-guide) · [Registry installation after publication](../../docs/REGISTRY-NATIVE.md)

| Where the binding comes from | Linking the Tidal runtime |
| --- | --- |
| Standalone Go archive, generated app or `--library` dependency | Always static, including in vendor mode. Use plain Go commands. The `tidal_static` tag is optional. |
| Full SDK or checkout’s `bindings/go` | Shared by default. Add `-tags tidal_static` to build, run and test with the static archive. |

## Start an app

With Python 3.9+ at the SDK root, choose a new directory for your app. The check reports prerequisites without installing anything. In a checkout with both `dist/` and a fresh local build, append `--prefix zig-out` to both Python commands to use the local build.

```sh
export CGO_ENABLED=1
python3 tools/doctor.py go --template jobs
python3 tools/new.py go go-jobs --template jobs
cd go-jobs
GOWORK=off go test ./...
GOWORK=off go run . --snapshot
```

Remove `--snapshot` to use the terminal. To start from another template, replace `jobs` in both `--template` arguments. Edit `main.go` and `main_test.go`. Keep `sdk/` with the app, including the archive for your target. The generated module can move independently of the full SDK. For an app-local vendor directory, run `GOWORK=off go mod vendor` and `GOWORK=off go test -mod=vendor ./...` from the app. The header and static archive live inside `sdk/bindings/go/` and travel with the module. The original examples live under `bindings/go/cmd/` in the full SDK. Inside a parent workspace, keep `GOWORK=off` for independent builds. To join the workspace, add the app to `go.work`. To vendor the whole workspace with Go 1.22+, use `go work vendor` at its root and leave workspace mode enabled for tests.

| Template | Try it | Headless preview |
| --- | --- | --- |
| `counter` (default) | Press Enter or click to count. Esc quits. | `--snapshot` (33 × 2) |
| `projects` | Search and preview Markdown. Enter prints the selection. Tab to Review for confirmation. | `--snapshot` |
| `jobs` | Press End to reach job 100,000. Enter prints its ID. | `--snapshot` or `--tsv --snapshot < queue.tsv` |
| `compose` | Enter adds a line. Ctrl+S prints the draft. | `--snapshot` or `--wrap=word --snapshot` |

In a generated Compose app, compare `go run . --wrap=word --snapshot` with `go run . --wrap=glyph --snapshot`. Word wrapping keeps “terminal” together. Glyph wrapping splits it across rows. Try `--wrap=prose` for mixed East Asian and Latin text. Omit `--snapshot` to edit a blank draft. All modes preserve the line breaks you enter. Without `--wrap`, long lines scroll horizontally.

Jobs takes tab-separated ID, name and status fields without a header. Try `printf 'ci-42\tBuild API\trunning\n' | go run . --tsv --snapshot` in the generated Jobs app. Interactive Jobs and Compose use the controlling terminal so you can redirect stdout, including on Windows with an attached console. Projects and Pick use the controlling terminal when input or output is redirected.

## Go task guide

| Task | In the v2.1.0 SDK |
| --- | --- |
| Build a CLI | [Add a local module](#add-tidal-to-an-existing-module), [check native files](#build-with-an-installed-or-copied-package) or [build on Windows](#windows-x64-preview). |
| Select rows | [Pick one label](#cancel-a-prompt-during-shutdown), [check multiple rows](#choose-multiple-rows) or [filter a changing list](#filter-a-changing-list). |
| Fit the screen | [Arrange panes](#keep-the-editor-visible-on-narrow-screens), [clip a custom row](#clip-a-custom-control) and [choose theme colors](#build-a-theme-from-three-colors). |
| Show keys and open a dialog | [Fit shortcut labels](#fit-shortcuts-on-one-row) and [route focus with `FocusRouter.Sync`](#route-focus-between-controls). |
| Edit text | [Validate a `Field`](#add-a-setting-and-validate-before-saving) or [paste into a draft](#paste-clipboard-bytes). |
| Show data | [Select table cells](#select-cells-in-a-data-grid) or [draw an image](#draw-images-in-terminal-cells). |
| Test without a terminal | [Replay a resize](#test-a-resize) or [save a frame as SVG](#save-a-screen-as-svg). |
| Run a CLI | [Wake the UI from a goroutine](#run-a-worker-without-polling) and [restore the terminal on exit](#restore-the-terminal-on-shutdown). |

**New in 2.1.0.** Use the matching Go package, headers and native library for the [responsive build queue](#keep-retry-and-quit-visible-on-a-small-screen), [scoped shortcuts](#bind-shortcuts-to-one-active-pane), [redraw limits](#limit-redraws-during-input-bursts), [picker confirmation](#check-what-enter-would-accept), [styled pickers](#style-an-embedded-picker), [nested dialogs](#open-help-over-review), [guarded draft submission](#edit-a-multiline-draft) or [focus-aware input](#ignore-input-while-the-terminal-is-unfocused).

## Save a screen as SVG

`Surface.SnapshotSVG` and `TestScreen.SnapshotSVG` return an owned UTF-8 string in the current color mode. Call `Step` first on a test screen to include pending changes. This helper writes a preview with `io` and the binding imported as `tidal`.

```go
func writePreview(out io.Writer, s *tidal.Surface) error {
    svg, err := s.SnapshotSVG(tidal.SVGOptions{VectorDots: true})
    if err != nil {
        return err
    }
    _, err = io.WriteString(out, svg)
    return err
}
```

Each cell occupies 10 × 20 SVG units. The viewer supplies text fonts. `VectorDots` draws Braille dots as circles for charts. Use `tidal.SVGOptions{}` to keep the glyphs. The matching native SDK limits each SVG to 64 MiB.

## Show progress without reading input

Use `PresentLive` to write progress to stderr while leaving stdout available for data. In a generated app, save this as `cmd/progress/main.go` and run `go run ./cmd/progress`. This keeps the starter and its tests intact. Redirect stderr to see just `Linked API` and `Build 2/2`, each on its own line.

```go
package main

import (
	"log"
	"os"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func progress() error {
	cols, rows, ok := ui.LiveSize(ui.LiveStderr)
	plain := !ok || cols < 12 || rows < 1
	s, err := ui.New(12, 1)
	if err != nil {
		return err
	}
	defer s.Close()
	if err := s.SetMode(ui.TerminalMode()); err != nil {
		return err
	}
	style := ui.Style{FG: 0x69e1e5}
	if _, err := s.Text(0, 0, "Build 1/2", style); err != nil {
		return err
	}
	if err := s.PresentLive(os.Stderr, ui.LiveFrame{Action: ui.LiveUpdate, Plain: plain}); err != nil {
		return err
	}
	if err := s.PresentLive(os.Stderr, ui.LiveFrame{Action: ui.LiveLog, Text: "Linked API", Plain: plain}); err != nil {
		return err
	}
	if _, err := s.Text(0, 0, "Build 2/2", style); err != nil {
		return err
	}
	return s.PresentLive(os.Stderr, ui.LiveFrame{Action: ui.LiveFinish, Plain: plain})
}

func main() {
	if err := progress(); err != nil {
		log.Fatal(err)
	}
}
```

Use the matching native SDK. `LiveSize(ui.LiveStderr)` works with piped stdin and stdout. It already reserves one column for wrapping, so this grid needs a terminal at least 13 columns wide. For long tasks, recheck before each refresh. Use plain output if the grid no longer fits or `ok` is false, including `TERM=dumb` and Windows consoles without VT processing.

Start on a fresh line and reserve the display below it. Use one writer and send messages through `LiveLog`. Use `LiveClear` to erase the block before switching modes or `LiveFinish` to keep it. For a custom sink, `RenderLive` returns Go-owned bytes. Flush buffered writers yourself.

## Windows x64 preview

Use 64-bit Go with cgo and a Windows GNU C compiler. The commands below use Zig 0.14.1 as the C compiler. The preview was cross-built with Go 1.24.4. Tests under Wine covered headless rendering plus Compose, Jobs, Projects, Choose and Worker in an isolated Win32 console. The [Windows Server 2025 job](https://github.com/Aero123421/tidal-kit/actions/runs/49320317437/job/151761530516) ran both static and shared cgo tests and built the vendored starter offline.

Start in the SDK root in PowerShell. **Source checkout only:** run these two commands first. Windows gives `dist/windows-x64/lib` priority over `zig-out/lib` unless you specify the local build.

```powershell
zig build native pixels native-static -Doptimize=ReleaseSafe
$env:CGO_LDFLAGS = '"-L' + (Resolve-Path ./zig-out/lib).Path + '"'
```

For either SDK, run the following commands. If you replaced native libraries in place, use `-a` with the Go commands to force a rebuild.

```powershell
$env:CGO_ENABLED = '1'
$env:CC = 'zig cc -target x86_64-windows-gnu'
Set-Location bindings/go
go test -tags 'tidal_static,tidal_pixels' ./...
go run -tags tidal_static ./cmd/projects --snapshot
go run -tags 'tidal_static,tidal_pixels' ./cmd/pixels --png tide.png
```

`tidal_static` links `tidal_static.lib`. The optional `tidal_pixels` API uses another object in the same archive. The resulting executable needs no Tidal DLL. For a shared build, omit `tidal_static`. The linker uses `tidal.lib` and optionally `tidal_pixels.lib`. Place the matching DLLs beside your executable. From the same directory in the full SDK run these commands. For a source build, change `../../dist/windows-x64/bin` to `../../zig-out/bin`.

```powershell
go build -tags tidal_pixels -o tide.exe ./cmd/pixels
Copy-Item ../../dist/windows-x64/bin/tidal.dll,../../dist/windows-x64/bin/tidal_pixels.dll .
.\tide.exe --snapshot
```

To generate a self-contained project, restore any previous `CGO_LDFLAGS` setting so the linker uses the bundled archive. Run `python tools/new.py go go-projects --template projects` at the SDK root with the same compiler settings. Append `--prefix zig-out` for a local build. Run `go test ./...` and `go run . --snapshot` inside `go-projects`. Generated projects link statically by default.

By default `Run` and `Pick` require interactive console input and output. To keep stdin and stdout free for pipelines, set `TerminalOptions{ControllingTTY: true}`. This opens `CONIN$` and `CONOUT$` on the process’s existing console. A detached process cannot open a session. From `bindings/go` in PowerShell, pipe two records into Jobs, select a row and press Enter. Only its ID goes to stdout.

```powershell
"ci-1`tBuild`tReady", "ci-2`tTest`tQueued" | go run -tags tidal_static ./cmd/jobs --tsv
```

Windows supports full-screen sessions. `Run`, `RunContext` and `PickWithOptions` return `ErrTerminalUnsupported` for otherwise valid requests with nonzero `InlineRows`. `NewTestScreen` emulates inline sessions on every supported platform. Use `--images=cells` for the interactive chart in Windows Terminal.

## Add Tidal to an existing module

From the directory containing your app’s `go.mod`, choose **one** way to create a fresh `third_party/tidal` directory.

**Standalone Go archive.** No Python or full SDK is needed. On Linux x86-64, put the tarball and its trusted checksum file beside your `go.mod`.

```sh
file=tidal-kit-go-2.1.0-linux-x64.tar.gz
sha256sum -c "$file.sha256" &&
  mkdir -p third_party &&
  mkdir third_party/tidal &&
  tar -xzf "$file" --strip-components=1 -C third_party/tidal
```

For Linux ARM64 or macOS ARM64, use the matching `linux-arm64` or `macos-arm64` suffix. On macOS, verify with `shasum -a 256 -c "$file.sha256"`. The full SDK guide `docs/INSTALL-NATIVE.md` covers package selection.

**Full SDK or checkout.** With Python 3.9+ and the SDK alongside your app in `../tidal-kit`, generate the dependency. For a local build, append `--prefix ../tidal-kit/zig-out` to select it even if `dist/` contains an older SDK.

```sh
mkdir -p third_party
python3 ../tidal-kit/tools/new.py go third_party/tidal --library
```

After either step, add these lines to your app’s `go.mod`.

```go
require github.com/Aero123421/tidal-kit/bindings/go/v2 v2.1.0
replace github.com/Aero123421/tidal-kit/bindings/go/v2 => ./third_party/tidal
```

Import `"github.com/Aero123421/tidal-kit/bindings/go/v2"` as `tidal`. Keep the `/v2` suffix. For a first program, see `third_party/tidal/README.md`. Run `go test ./...` and `go build ./...` from your app root. For a single main package use `go run .`.

Keep the dependency together, including `tidal.h`, `libtidal_static.a`, `tidal_pixels.h`, `libtidal_pixels_static.a` and `link.go`. On Windows one `tidal_static.lib` supplies both APIs. The generated `link.go` includes archive digests. Upgrade the whole package together so Go sees the new build input. If you vendor dependencies, run `go mod vendor` after adding the import and after each upgrade. Include `LICENSE` and `NOTICE` with your binary. If you ship the pixel renderer, also include `LICENSE-Inter.txt` from the dependency or the full SDK’s `src/fonts/` directory.

Keep the dependency's `.gitignore` so Git can track its native inputs. If you commit `vendor/`, include `vendor/modules.txt`. If Git ignores `vendor/`, keep the original dependency in a tracked location such as `third_party/tidal` or the starter’s `sdk/` and run `go mod vendor` after checkout to restore the copy.

## Build with an installed or copied package

If you installed the standalone or generated dependency above, you’re ready to build. No additional cgo paths are needed.

To use the full SDK in place, change the replacement path to `../tidal-kit/bindings/go`. This binding defaults to shared linking. Keep the SDK in place and use `-tags tidal_static` for static builds and tests.

If you copied or vendored the full SDK’s Go package, the header and archive live outside the module. Point cgo to the matching native SDK. For example, from an app beside the full SDK on Linux x86-64 run these commands in a fresh shell.

```sh
prefix="$PWD/../tidal-kit/dist/linux-x64"
export CGO_ENABLED=1
export CGO_CFLAGS="\"-I$prefix/include\""
export CGO_LDFLAGS="\"-L$prefix/lib\""
go build -tags tidal_static ./...
```

Use `linux-arm64` or `macos-arm64` for the corresponding target, or set `prefix` to the absolute path of a local `zig-out` build. After swapping an archive, use `go build -a -tags tidal_static ./...` once to bypass cached objects. For shared linking, omit the tag and provide the matching shared library at runtime. In a development shell set `LD_LIBRARY_PATH` on Linux or `DYLD_LIBRARY_PATH` on macOS to `$prefix/lib`.

If you see `undefined symbol: tidal_hint_guide`, check which library the operating system loads at runtime. Point it to the same build you linked. An older library can report ABI 1 and still lack this function.

## Explore the full SDK

From the full SDK root, try the examples directly without generating an app.

```sh
cd bindings/go
export CGO_ENABLED=1
go run -tags tidal_static ./cmd/projects --snapshot
go test -tags tidal_static ./...
```

The snapshot renders an 80 × 12 grid without opening a terminal. Omit `--snapshot` to type a filter, use ↑/↓ and press Enter to print the original label. Esc cancels. For a pipeline, [choose](cmd/choose/main.go) reads lines from stdin and prompts on the controlling terminal. The prompt uses six inline rows on Linux and macOS and the full screen on Windows.

The full SDK includes `docs/GO-COMPONENTS.md` for layout, lists and editing, `docs/TEST-SCREEN.md` for headless tests and `docs/INSTALL-NATIVE.md` for platform and linking details. From your own module, use `go doc github.com/Aero123421/tidal-kit/bindings/go/v2` to browse the core API.

## Choose multiple rows

```sh
printf 'build\ntest\ndeploy\n' | go run -tags tidal_static ./cmd/choose --multi
```

Tab checks or unchecks a row and advances. Shift+Tab moves back as it
toggles. F2 toggles in place. Type to filter, including spaces. Ctrl+T
checks every match, or clears them when all matches are checked. Hidden
checks survive filtering. Enter prints the checked lines in input order,
including duplicates. In search, Enter prints the current row if nothing is
checked. Esc cancels without output.

`indices, err := tidal.PickMany(labels)` returns zero-based indices into
`labels`. Use `PickManyCLI(labels, term)` in a standalone command or
`PickManyContext(ctx, labels, term)` with your own context. A dismissal
returns a nil slice and nil error. A cancelled context returns a nil
slice and an error.

For an embedded list, call `NewMultiPicker(labels)` and defer `Close`.
In a form, let the focus router consume Tab and Shift+Tab. F2 still
toggles a row, and Shift+Up or Shift+Down extends the range. Use
`SetChecked(i, true)` to preselect an original row. On `PickConfirmed`,
read `indices, err := picker.Checked()`.
`Selected()` tracks the preview row separately. `Reset()` clears all checks.

### Review hidden checks with F3

**New in 2.1.0.** Use the matching header and library. The v2.0.0 download lacks review. In `choose --multi`, check **build**, type `test`, then press F3 to see **build** even though the filter hid it. F2 removes or restores a check in place. Esc or F3 returns to the same search and keeps the edits. Enter in review needs at least one check.

Embedded lists leave F3 to your app. After `NewMultiPicker`, opt in with `if err := p.SetReviewEnabled(true); err != nil { return err }`. Check `open, err := p.Reviewing()` before intercepting Esc. While open, forward Esc to the picker. Both methods return `ErrRange` on a single picker. Redraw on `PickChanged`. Enter and clicks wait for the first draw after either transition. During review, `Count()` stays at the opening row count. Use the length of the slice returned by `Checked()` for the current output count.

### Check what Enter would accept

**New in 2.1.0.** Use this Go package with the matching header and native library. The v2.0.0 downloads lack this API.

Call `p.CanConfirm()` after drawing to decide whether to show an Enter hint. It returns `(bool, error)`. To explain the action, use `p.Confirmation()` instead. Both work with `NewPicker` and `NewMultiPicker` without changing the selection or any checks.

```go
func enterHint(p *tidal.Picker) (string, error) {
    status, err := p.Confirmation()
    if err != nil { return "", err }
    switch status {
    case tidal.ConfirmCurrent:
        return "Enter Select row", nil
    case tidal.ConfirmChecked:
        return "Enter Accept checked", nil
    default:
        return "", nil
    }
}
```

Only those two states allow plain Enter. A checklist accepts all checks, including hidden rows, even with zero matches. Without checks it accepts and checks the current row. If you see `ConfirmStale`, redraw before retrying. On a single line, moving between identical labels can require a redraw even with no visible change. Your app still owns focus, disabled state and validation. Send the actual key to `Handle` and commit only on `PickChosen` or `PickConfirmed`.

**日本語**　この機能は開発版の Go パッケージ、ヘッダー、ネイティブライブラリを組み合わせて使います。v2.0.0 配布版では使えません。`CanConfirm()` は Enter で確定できるかを、`Confirmation()` はその理由を、状態を変えずに返します。`ConfirmCurrent` は現在の行、`ConfirmChecked` は検索で隠れた項目を含むチェック済みの全件が対象です。1 行表示では同名の行に移動しただけでも `ConfirmStale` になるため、再描画してください。実際の確定には `Handle` の結果を使います。

### Style an embedded picker

**New in 2.1.0.** Use this checkout's Go package, header and runtime together. The v2.0.0 download supports `Draw`. The new `DrawStyled` method works with both `NewPicker` and `NewMultiPicker`. Start with `tidal.DesignSystem{}` for Harbor, or pass the same system you use to draw the surrounding panel.

This example keeps an earlier check while the user searches for a different file. Save it as `choices.go` outside the package directory and run `go run -tags tidal_static /path/to/choices.go` from `bindings/go` after building `native-static`.

```go
package main

import (
    "fmt"
    "log"

    tidal "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func main() {
    s, err := tidal.New(36, 5)
    if err != nil { log.Fatal(err) }
    defer s.Close()
    p, err := tidal.NewMultiPicker([]string{"docs", "build", "tests"})
    if err != nil { log.Fatal(err) }
    defer p.Close()

    paper, err := tidal.ThemePreset(tidal.PresetPaper)
    if err != nil { log.Fatal(err) }
    sys := tidal.DesignSystem{Theme: &paper, Styles: map[tidal.DesignPart]tidal.StylePatch{
        tidal.PartFooter: {Add: tidal.Bold},
    }}
    if err := p.SetChecked(0, true); err != nil { log.Fatal(err) }
    if _, err := p.Handle(tidal.Event{Kind: tidal.Key, Rune: 'b'}); err != nil { log.Fatal(err) }
    if err := p.DrawStyled(s, s.Area(), tidal.StateFocused, sys); err != nil { log.Fatal(err) }
    text, err := s.Snapshot()
    if err != nil { log.Fatal(err) }
    fmt.Println(text)
}
```

The preview shows `build` and `1 checked  1 hidden`. Use `PartField` for the filter, `PartMarker` for the pointer, `PartRow` for the row background and `PartBody` for the label. Set `Opacity: 255` when replacing a color. Spacing overrides do not change picker hit regions.

Draw each frame with an absolute rectangle. Its right and bottom edges must be at most 8192 before clipping. A single picker click moves the selection. Enter confirms. A checklist click toggles a check. Pass zero for idle, `StateFocused` for keyboard focus or `StateDisabled` to dim the control. Other state flags are invalid. **Disabled wins over focus and affects drawing only.** Exclude disabled pickers from input routing, including mouse and paste events.

### Share a style across editors

**New in 2.1.0.** Use the same `PartField` patch for the picker filter, a one-line title and a multiline draft. Pass separate rectangles from your layout. The title paints only the first row of its rectangle.

```go
func drawForm(s *tidal.Surface, title *tidal.Field, draft *tidal.TextArea, line, body tidal.Rect) error {
    sys := tidal.DesignSystem{Styles: map[tidal.DesignPart]tidal.StylePatch{
        tidal.PartField: {Add: tidal.Underline},
    }}
    if err := title.DrawStyled(s, line, "Title", tidal.StateFocused, sys); err != nil {
        return err
    }
    return draft.DrawStyled(s, body, 0, sys)
}
```

Give `StateFocused` to the active editor for IME cursor placement. `StateDisabled` overrides focus and hides the caret. Skip input routing to disabled editors in your event loop. For the v2.0.0 download, keep using `Draw` with a `Theme`.

## Restore the terminal on shutdown

Use `tidal.RunCLI(app, opts)` in a standalone command. Go cancels
the session on interrupt, SIGTERM or SIGHUP where supported. A signal
interrupts an input wait and, on Linux and macOS, can stop a stalled frame.
The app attempts to restore terminal settings before returning an error
matching `context.Canceled`.
Typed Ctrl+C in the prompt still uses the app's [Ctrl+C policy](#handle-ctrlc-in-your-app). If your host already handles
signals, pass its context to `RunContext`. Plain `Run` and `RunContext`
install no signal handlers.

`RunCLI`, `PickCLI` and `PickManyCLI` also let you exit an unfinished
bracketed paste. After 500 ms of input silence, press Ctrl+C on its own.
The session ends normally, without submitting a draft or returning any
checked rows. This works even if your app handles Ctrl+C as a shortcut.
These three helpers require the matching native library with
`TIDAL_INTERRUPT_PASTE`.

For example, [Projects](cmd/projects/main.go) can write a selection to a pipe.

```go
term := tidal.TerminalOptions{ControllingTTY: !tidal.StandardTTY()}
if err := tidal.RunCLI(app, tidal.Options{Mouse: true, Terminal: term}); err != nil {
    return err
}
// Now write the result to stdout.
```

`StandardTTY()` checks whether both stdin and stdout are terminals.
It does not check foreground ownership. With `ControllingTTY: true` the
UI uses `/dev/tty` or the attached Windows console. If your command should
run unattended when redirected, use the same check to choose a headless
path instead. Keep the UI out of pipelines and report errors after return.

## Cancel a prompt during shutdown

For a standalone command, `PickCLI` and `PickManyCLI` use the same scoped
signal handling as `RunCLI`. They stop listening for signals before returning,
so Ctrl+C still works if a later write blocks on a slow pipe.

```go
func choose(labels []string) (string, bool, error) {
    term := tidal.TerminalOptions{ControllingTTY: true}
    i, ok, err := tidal.PickCLI(labels, term)
    if err != nil || !ok { return "", false, err }
    return labels[i], true, nil
}
```

The index refers to the original slice. Esc, Ctrl+C typed in the prompt
and EOF return `ok=false` with a nil error when cleanup succeeds.

If your host manages signals or deadlines, use
`tidal.PickContext(ctx, labels, term)`. Context cancellation interrupts an
input wait and returns `ok=false` with an error matching `ctx.Err()`.
On Linux and macOS it can also interrupt stalled terminal output. Check
`errors.Is(err, tidal.ErrTerminalIO)` separately because cleanup can fail too.
`PickContext` installs no process signal handlers. `Pick` and `PickWithOptions`
use a background context.

`Run` and `Pick` use `tidal.TerminalMode()`. A nonempty `NO_COLOR` or `TERM=dumb` selects monochrome. Truecolor hints and Windows Terminal take priority over a `-256color` suffix. Offscreen surfaces start in RGB. Use `s.SetMode(tidal.TerminalMode())` to preview the terminal palette.

## Ignore input while the terminal is unfocused

The `compose` starter protects drafts from stray edits and Ctrl+S when the
terminal reports focus loss. To opt in, add `func (*model) FocusedInput() bool { return true }` to your app.

This checkout requires a matching native build for this option. The v2.0.0
library rejects the flag. Apps default to off. The runtime and `TestScreen`
read the setting once at startup. On this checkout, standalone picker
prompts such as `Pick` and `PickMany` enable it automatically.

Both focus events and wake notifications still arrive. While unfocused,
keys, mouse input and paste are discarded. The built-in Ctrl+C exit still
works. If your app handles Ctrl+C as a key, that key is discarded too.
Process signals and stalled-paste recovery keep their usual behavior.

Cancel any in-progress gesture on focus loss. After focus returns, a drag
needs a new press and paste needs a new start. Focus escape sequences inside
bracketed paste remain literal data. Terminals without focus reporting
cannot provide this protection.

## Handle Ctrl+C in your app

By default Ctrl+C quits before `Event` runs. To use it for a shortcut,
add `func (m *model) QuitOnCtrlC() bool { return false }`. Then handle
`e.Kind == tidal.Key && e.Code == tidal.Char && e.Rune == 'c' && e.Mods == tidal.Ctrl`
in `Event`. Keep another exit key such as Esc.

`Run`, `RunCLI`, `RunContext` and `NewTestScreen` read the setting once per session.
An ordinary bracketed paste delivers byte 3 as `PasteByte`. Only `RunCLI`
recognizes the [stalled paste exit](#restore-the-terminal-on-shutdown) in
an app. `QuitOnCtrlC` leaves context cancellation, process signals and
standalone picker prompts unchanged.

## Track hover and subcell positions

Pass `tidal.Options{Mouse: true}` to `Run` or `RunContext` for presses, drags, releases and wheel events. To receive motion without a pressed button, add `MouseOptions() tidal.MouseOptions` and return `tidal.MouseOptions{Hover: true}`. Your ordinary `Event` method receives hover as `Mouse`, `MouseNone`, `Move`.

For a chart crosshair, request pixel samples too. Store `x` and `y` as `float64` on your model. This example tracks hover and delegates clicks and drags to your existing event handler.

```go
func (m *model) MouseOptions() tidal.MouseOptions {
    return tidal.MouseOptions{Hover: true, Pixels: tidal.MousePixelsAuto}
}

func (m *model) MouseEvent(e tidal.Event, p tidal.MousePixels) tidal.Action {
    if e.Action == tidal.Move && e.Button == tidal.MouseNone {
        m.x, m.y = e.MousePosition(p)
        return tidal.Redraw
    }
    return m.Event(e)
}
```

When present, `MouseEvent` receives each mouse event **instead of** `Event`, including cell-only reports. The other events still go to `Event`. Pass the original `e` to widgets and focus routing. Its `X` and `Y` are always absolute zero-based cells. Check bounds before indexing, as a release can land outside the screen.

`MousePosition` returns fractional cells at the pixel center or, without a sample, the cell center. For example, pixel (19, 68) in an 8 × 16 grid of pixels per cell maps to (2.4375, 4.28125). A cell-only report for (2, 4) gives (2.5, 4.5). Use `p.Available()` when you need to distinguish the two. When available, `p.X` and `p.Y` are absolute zero-based pixels.

- `MousePixelsAuto` probes local Kitty on Linux and macOS. It stays in cells over SSH, inside multiplexers and with `ControllingTTY`. Use `MousePixelsZero` or `MousePixelsOne` only for a terminal with a known reporting origin. Every pixel mode requires a confirmed terminal response and an exact pixel grid. Windows supports hover and uses cell positions.
- The app loop reads `MouseOptions` once. Mouse tracking requires a full screen. Nonzero settings without `Options.Mouse`, or a pixel request without `MouseEvent`, return `ErrRange`. Omit the optional methods to keep the default behavior.
- For headless tests, `TestScreen.DispatchMouse(e, sample)` accepts a pixel sample inside the specified cell. Use `Dispatch(e)` or `Feed` to exercise cell fallback.

## Distinguish clicks and drags

Keep a zero-value `tidal.Gesture` per target. When drawing, call
`result, err := m.gesture.Sync(view.Bounds())` with the painted, absolute
cell rectangle. Discard any drag preview on `tidal.GestureCancelled`.
Call `Cancel()` if the target changes identity in the same rectangle.

Set `m.started = time.Now()` once. Feed each event at arrival, including moves
and releases outside the target. Pass the sample from `MouseEvent` or
`tidal.MousePixels{}` from `Event`. Keep routing keys, paste and focus events
to their handlers even when they cancel a drag.

```go
func (m *model) track(e tidal.Event, p tidal.MousePixels) error {
    ms := uint64(time.Since(m.started).Milliseconds())
    result, err := m.gesture.Handle(e, ms, p)
    if err != nil {
        return err
    }
    switch result {
    case tidal.GesturePressed:
        m.startX, m.startY = e.MousePosition(p)
    case tidal.GestureClicked:
        m.selectAt(e.X, e.Y, m.gesture.Clicks())
    case tidal.GestureDragged, tidal.GestureReleased:
        x, y := e.MousePosition(p)
        m.dragTo(x, y, result == tidal.GestureReleased)
    case tidal.GestureCancelled:
        m.discardPreview()
    }
    return nil
}
```

The first click arrives immediately. Repeated clicks count up to three with
a 400 ms window from release to next press. Moving to another cell or more
than three pixels on either axis starts a drag, even on release alone.
Use `tidal.NewGesture(0, 0)` for single clicks and exact pixel matching.

## Limit redraws during input bursts

**New in 2.1.0.** With a matching native library, add this method to your
app to combine frequent redraws during typing, dragging or scrolling.

```go
func (*model) MaxRedrawFPS() int { return 30 }
```

The first frame draws immediately. Keep updating your model on each event
and returning `tidal.Redraw`. The next eligible draw shows the latest state,
even if input stops. Tick and wake callbacks still run between frames.
Quitting never waits for a draw.
Resizing or changing focus bypasses the wait. The limit also applies to
`RequestFrame`. It never starts an animation.

`Run` and `NewTestScreen` read the method once. Omit it or return zero for
immediate redraws. Values outside 0..240 return `tidal.ErrRange`. At 30 FPS,
after an initial `screen.Step(0)` and a redraw request, `screen.Step(33*time.Millisecond)`
still returns `drew == false`. One more millisecond lets the pending draw run.

## Animate only while a value changes

Keep a `tidal.Transition` in `m.level` and change `m.target` on input,
returning `tidal.Redraw`. The zero value starts at zero. In `Draw`, use the
same frame clock for retargeting and sampling. Times are in seconds.
Repeating a target, duration and curve preserves the original timeline.

```go
func (m *model) Draw(s *tidal.Surface) error {
    frame, ok := s.FrameInfo()
    if !ok { return tidal.ErrNoFrame }
    if err := m.level.Retarget(frame.Seconds, m.target, 0.25, tidal.EaseOut()); err != nil {
        return err
    }
    value, active, err := m.level.Sample(frame.Seconds, frame.ReducedMotion)
    if err != nil { return err }
    if active {
        if _, err := s.RequestFrame(60); err != nil { return err }
    }
    if err := s.Clear(0); err != nil { return err }
    _, err = s.Text(0, 0, fmt.Sprintf("%.1f%%", value), tidal.Style{FG: 0xffffff})
    return err
}
```

Each request schedules one draw. The fastest request wins, and an earlier
redraw replaces it. Requests pause without focus. Set `TIDAL_REDUCED_MOTION=1`
or `REDUCE_MOTION=1` to suppress requests and settle the example immediately.
Ticks and wakes stay independent. For deterministic tests, `TestScreen.Step`
advances the clock and `screen.SetReducedMotion(true)` changes the preference.

## Add a slider

Initialize a model field once with `gain, err := tidal.NewSlider(100, 25)`.
Check the error and keep the slider between frames. In `Draw`, call
`result, err := gain.Draw(s, track, tidal.SplitColumns, focused, theme)`.
`SplitRows` puts the maximum at the top. For custom painting, use
`gain.Sync(track, axis)` and draw at `gain.Fraction()`.

Pass focused keys to `gain.Handle(e)` and mouse events to
`gain.Handle(e, p)`. While `gain.Dragging()`, forward moves and releases
even outside the track. Redraw on `SliderPreview`, `SliderChanged` or
`SliderCancelled`. Save `gain.Value()` on `SliderChanged`. A resized track
can return `SliderCancelled` from `Draw` itself, restoring the pre-drag value.
Call `gain.Cancel()` on focus transfer.

## Keep the editor visible on narrow screens

Call `tidal.Arrange` with an absolute rectangle on every resize. Here a 24-column editor is required. The action pane has higher priority than the sidebar.

```go
func editorLayout(bounds tidal.Rect) (tidal.Arrangement, error) {
    return tidal.Arrange(bounds, tidal.SplitColumns, 2,
        tidal.TrackSpec{Min: 12, Max: 16, Priority: 1},
        tidal.TrackSpec{Min: 24},
        tidal.TrackSpec{Min: 10, Max: 10, Priority: 2},
    )
}
```

At 35 columns, `Rects[0]` is empty. The editor and action pane keep their indices and `Gap` shrinks to one cell. Check the error, then use the same rectangles for drawing and mouse input. If `Fits` is false, all rectangles are empty and you can draw a compact fallback. Use `tidal.SplitRows` to stack panes. No surface is needed.

## Resize two panes

Keep a [Split](split.go) on your app model. Its zero value works immediately, copies are independent and there is no `Close`. Call `Layout` in every `Draw`. This example gives the list 40% of the usable width. Below 21 columns only the preview remains visible.

```go
func drawPanes(s *tidal.Surface, split *tidal.Split) error {
    p, err := split.Layout(s.Area(), tidal.SplitOptions{
        MinFirst: 8, MinSecond: 12, InitialPercent: 40, KeepSecond: true,
    })
    if err != nil { return err }
    theme := tidal.DefaultTheme()
    if err := s.Clear(theme.BG); err != nil { return err }
    if err := s.Label(p.First, "Files", tidal.AlignLeft, theme); err != nil { return err }
    if err := s.Label(p.Second, "Preview", tidal.AlignLeft, theme); err != nil { return err }
    d := p.Divider
    return s.Fill(d.X, d.Y, d.Width, d.Height, '│', tidal.Style{FG: theme.Accent, BG: theme.BG})
}
```

Enable `tidal.Options{Mouse: true}`. In `Event`, call `used, err := split.Handle(e, focused)` with the original absolute event. Check the error, then redraw if consumed. Use `focused = true` only for the divider with keyboard focus. Left and Right move it one column, Shift moves five, Home and End reach the limits and Enter resets it. With `Axis: tidal.SplitRows`, use Up and Down and paint a horizontal divider.

Forward left drags and releases outside the divider too. Middle-click resets the split. Esc cancels a drag. Focus loss and `PasteBegin` also cancel but return `used == false`. If `split.Dragging()` changed, redraw and still pass those events on. Save `split.Position()` after the drag ends. Restore it with `split.SetPosition(n)` before the next layout. The value is in basis points (5250 means 52.5%) or zero for the initial percentage.

## Route focus between controls

In [Projects](cmd/projects/main.go), type a filter, then press Tab and Enter or click **Review**. Use Tab or Shift+Tab to switch between Print and Cancel. Esc closes the dialog and restores focus to Review if it still fits. Tab back to the picker to edit the same query. With the picker focused, Enter prints the chosen result. On one row, the query and result share the line. Wait for the new result to appear before confirming. Fewer than six columns require a wider terminal.

If a resize hides the focused Review button, focus pauses. Enter cannot
suddenly print a result. Press Tab to focus the filter, or grow the screen
to restore Review. When a rejected paste makes Review unavailable, Projects
disables the button so focus returns to the filter for editing.

Use [FocusRouter](focus.go) when a screen has more than one interactive control. Allocate it once with `focus, err := tidal.NewFocusRouter(2)`, check the error and defer `focus.Close()`. Keep stable nonzero IDs on the model. In `Draw`, register the current cell rectangles in paint order before drawing the controls.

```go
focused, err := focus.Sync(s, []tidal.FocusRegion{
    {ID: searchID, Area: list},
    {ID: reviewID, Area: button, Disabled: !selected, Capture: true},
}, false)
if err != nil {
    return err
}
if err := picker.Draw(s, list, focused == searchID, theme); err != nil {
    return err
}
held, err := focus.Pressed()
if err != nil {
    return err
}
state := tidal.ButtonNormal
switch {
case !selected:
    state = tidal.ButtonDisabled
case held == reviewID:
    state = tidal.ButtonPressed
case focused == reviewID:
    state = tidal.ButtonFocused
}
return s.ButtonState(button, "Review", state, theme)
```

In `Event`, call `r, err := focus.Handle(e)` once. Check the error, then read
`id, err := focus.Confirmed()` before routing another event or changing the
layout. Open the dialog if `err == nil && id == reviewID`. Forward the original
event to the picker if `r.Target == searchID`, even when `r.Consumed` blocks
application shortcuts.

With `Capture: true`, releasing the left button over the original control
confirms it. Drag out to cancel or back in to confirm. Read `focus.Pressed()`
after `Sync` to paint the held state. Projects underlines the button while
held, including in monochrome. Redraw on press, motion and release, even if focus
stays put. Plain Enter and Space confirm without capture. For actions that
should fire immediately on press, check `r.Activated` instead.

For irreversible actions, require a fully readable caption as well as
confirmation. A button can still receive Enter or a click on exposed padding
when an overlay hides its label. Immediately after `Handle`, check both
conditions on the UI goroutine.

```go
func confirmDelete(focus *tidal.FocusRouter, deleteID tidal.FocusID) (bool, error) {
    id, err := focus.Confirmed()
    if err != nil || id != deleteID { return false, err }
    caption, err := focus.ButtonCaption(id, "Delete")
    return caption == tidal.CaptionFull, err
}
```

Pass the same original label used for `ButtonState`. The check uses geometry
from `Sync`, so register every overlay in paint order. `CaptionPartial` means
at least one whole non-space glyph remains. `CaptionHidden` includes a lone
truncation mark and stale or disabled controls. A resize to different
dimensions or a closed surface retires the layout until the next `Sync`.
A press cannot carry over to a different surface with identical controls.

For a dialog, call `Sync` with the last argument set to `true` and mark its children `Modal: true`. If a resize hides all buttons, call `Sync(s, nil, true)` to block input behind the dialog. The focused ID returns when the buttons reappear. The next nonmodal sync restores the previous control if still available. See the full SDK’s `docs/GO-COMPONENTS.md` for capture, paste handling and headless tests.

### Open Help over Review

With a matching SDK built after v2.0.0, call `SyncPath` on each draw with
the open dialog IDs, outermost first. Keep each ID stable across redraws.
A replacement dialog needs a fresh ID even if it reuses the same controls.
The path accepts up to 16 distinct nonzero IDs, independent of control IDs.
The boolean `Sync` uses an empty path for the main screen and `[]uint32{1}`
for a single dialog.

```go
func syncReview(s *tidal.Surface, focus *tidal.FocusRouter, helpOpen bool) (tidal.FocusID, error) {
    if helpOpen {
        closeHelp := tidal.FocusRegion{ID: 30, Area: tidal.Rect{Y: 4, Width: 8, Height: 1}, Modal: true}
        return focus.SyncPath(s, []tidal.FocusRegion{closeHelp}, []uint32{7, 9})
    }
    return focus.SyncPath(s, []tidal.FocusRegion{
        {ID: 20, Area: tidal.Rect{Y: 2, Width: 8, Height: 1}, Modal: true},
        {ID: 21, Area: tidal.Rect{X: 9, Y: 2, Width: 8, Height: 1}, Modal: true},
    }, []uint32{7})
}
```

Register only the top dialog’s controls as modal. If it cannot fit, keep its
path with an empty region slice. When toggling Help, call `focus.Invalidate()`,
check the error and request a redraw. Closing Help restores control 21 if it
opened Help. A disabled or removed target falls back to the first eligible
control. A clipped target waits until it fits or the user navigates elsewhere.

### Navigate a button grid with arrow keys

`Handle` leaves arrows for the focused control. After calling it once, opt in
for controls that have no use for those keys. Here `r` is the result of
`focus.Handle(e)` and `isButton` checks the target ID. The handler returns
`(tidal.Action, error)` as in Projects.

```go
if e.Kind == tidal.Key && e.Mods == 0 && isButton(r.Target) {
    id, err := focus.MoveFocus(e.Code)
    if err != nil {
        return tidal.Quit, err
    }
    if id != 0 {
        return tidal.Redraw, nil
    }
}
// Continue normal dispatch, including Enter and Space.
```

`focus.Neighbor(e.Code)` previews the same ID without moving focus. Both
methods use the clipped rectangles from the last `Sync` in the active layer.
They prefer controls aligned with the current row or column, skip disabled
and pointer-only controls, and return zero on a non-arrow or at the edge.
Tab and Shift+Tab still wrap in registration order.

### Add a setting and validate before saving

Use the same states with `s.Checkbox(area, "自動更新", checked, state, theme)`.
Register its first row with `Capture: true` and toggle `checked` only when
`focus.Confirmed()` returns that control's ID. To disable either control,
set both `FocusRegion.Disabled` and the visual state `tidal.ButtonDisabled`.
`s.Button` remains available for a simple focused flag.

For a Save button or shortcut, check the field at activation time.

```go
name, ok, err := field.Submission()
if err != nil { return err }
if !ok { return fmt.Errorf("finish or correct the edit") }
if name == "" { return fmt.Errorf("enter a name") }
```

An empty field can submit. The last line is an application rule.
`Submission` leaves pending pastes and rejected edits alone and returns
`ok=false` for either. If a resize or focus change drops the paste target,
call `field.CancelPaste()` and check its error. A cancelled paste preserves
the previous text but blocks submission until a successful edit, a successful
`Set` or Esc. For a status line, use `s.LabelStyle(area, message,
tidal.AlignLeft, tidal.Style{FG: theme.Accent, BG: theme.BG, Attrs: tidal.Bold})`
to keep emphasis and a glyph-aware ellipsis.

### Align labelled inputs

`FormRow` draws a label, a status marker and one line of supporting text.
It leaves the input to your control. Here the row starts at (2, 1).
The layout uses local coordinates, so convert `parts.Input` to absolute
bounds once for both focus and painting.

```go
func drawHost(s *tidal.Surface, focus *tidal.FocusRouter, host *tidal.Field) error {
    panel, err := s.View(tidal.Rect{X: 2, Y: 1, Width: 36, Height: 3})
    if err != nil { return err }
    theme := tidal.HighContrastLight()
    row := tidal.FormRow{
        Label: "Host", LabelWidth: 8, MinInput: 12, ReserveMessage: true,
        Status: tidal.FormPending, Message: "Checking…",
    }
    parts, err := panel.FormRow(panel.Area(), row, theme)
    if err != nil { return err }
    input, err := panel.View(parts.Input)
    if err != nil { return err }
    area := input.Bounds()
    id, err := focus.Sync(s, []tidal.FocusRegion{{ID: 1, Area: area, Capture: true}}, false)
    if err != nil { return err }
    return host.Draw(s, area, "example.org", id == 1, theme)
}
```

Keep `host` and `focus` alive between draws. Enable `Options.Mouse` and
pass each event to `focus.Handle`. If the returned target is 1, forward the
original event to `host.Handle`, including absolute mouse coordinates.
For multiple fields, register all inputs in one `Sync` call.

Choose a common `LabelWidth` at least as wide as the longest label.
`tidal.MeasureFormRow(width, 0, row)` returns the desired `Height` without
drawing. A short pane can stack or clip the caption. `ReserveMessage` keeps
the input stable while its status changes between `FormNormal` (no marker),
`FormPending` (~), `FormValid` (+) and `FormInvalid` (!). Omit the theme in
`Surface.FormRow` or `Canvas.FormRow` to use `DefaultTheme()`.

### Ignore stale validation results

Keep all edits, checks and model updates on the UI goroutine. Each method
locks separately, so editing the field concurrently could invalidate the
check. Call these helpers from `Event` and [`Wake`](#deliver-work-to-the-ui)
respectively. Have the worker take a copy of the name and return the
revision with its message.

```go
func (m *model) checkName() error {
    name, ok, err := m.field.Submission()
    if err != nil || !ok { return err }
    revision, err := m.field.Revision()
    if err != nil { return err }
    m.enqueueValidation(name, revision)
    return nil
}

func (m *model) applyCheck(revision uint64, message string) error {
    current, err := m.field.Revision()
    if err != nil || current != revision { return err }
    _, ok, err := m.field.Submission()
    if err != nil || !ok { return err }
    m.status = message
    return nil
}
```

A successful edit or `Set` changes the token even when the byte length
stays the same or the user types the original name again. Moving the cursor
and changing the selection keep the token. A pending paste or rejected
edit also keeps it, which is why the second `Submission` check matters.
Discard outstanding results if you replace the field.

## Fit shortcuts on one row

Give essential actions a higher priority (0–255). Each hint stays whole.
A nil `Compact` requires the full label. A pointer to an empty string
allows the key alone. At 14 columns this example shows `Enter Save Esc`.

```go
func drawFooter(s *tidal.Surface, area tidal.Rect, held *int) (tidal.HintSpans, error) {
    save, bare := "Save", ""
    items := []tidal.Hint{
        {Key: "F1", Label: "Help"},
        {Key: "Enter", Label: "Save changes", Compact: &save, Priority: 10},
        {Key: "Esc", Label: "Quit", Compact: &bare, Priority: 9},
    }
    style := tidal.DuskTheme().HintStyle()
    style.Pressed = held
    return s.Hints(area, items, style)
}
```

`Surface.Hints` and `Canvas.Hints` replace the first clipped row.
`tidal.MeasureHints(width, items, style)` computes the same layout without
drawing. Each returns one span per input in declaration order. Hidden hints
have zero width. Use up to 64 hints and 1 MiB of UTF-8 in total.

On the footer row, call `index, ok := spans.Hit(mouseX - area.X)` with the
absolute left edge of the row. Gaps have no target. `Pressed` takes an
optional zero-based input index and changes only the appearance. Handle
keys and clicks in the app, redrawing and cancelling stale presses when
the layout or actions change.

### Keep Retry and Quit visible on a small screen

**New in 2.1.0.** The v2.0.0 downloads lack the workspace, shortcut bar and guide APIs below. Build the native library and generate a fresh project from this checkout with Zig 0.14.1 and Python 3.9+ at the repository root.

```sh
zig build native-static -Doptimize=ReleaseSafe
python3 tools/new.py go queue-go --prefix zig-out
cd queue-go
```

Create `cmd/queue`, save the code as `cmd/queue/main.go` and run `GOWORK=off go run ./cmd/queue`. It prints two previews without opening a terminal.

```go
package main

import (
    "fmt"
    "log"

    tidal "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func preview(width int) error {
    s, err := tidal.New(width, 2)
    if err != nil { return err }
    defer s.Close()

    theme, err := tidal.ThemePreset(tidal.PresetHarbor)
    if err != nil { return err }
    sys := tidal.DesignSystem{Theme: &theme}
    body := tidal.Rect{Width: width, Height: 1}
    panes, err := sys.Split(body, tidal.WorkspaceOptions{})
    if err != nil { return err }
    job := tidal.WorkspaceRow{Label: "Build 42", Meta: "Failed", State: tidal.StateSelected}
    if _, err := s.WorkspaceRow(panes.List, job, sys); err != nil { return err }
    if panes.HasDetail {
        reason := tidal.WorkspaceHeading{Title: "Unit test timeout"}
        if err := s.WorkspaceHeading(panes.Detail, reason, sys); err != nil { return err }
    }

    footer := tidal.Rect{Y: 1, Width: width, Height: 1}
    keys := []tidal.Hint{
        {Key: "R", Label: "Retry", Priority: 2},
        {Key: "F1", Label: "Help"},
        {Key: "Q", Label: "Quit", Priority: 1},
    }
    bar, err := s.HintBar(footer, keys, tidal.HintBarOptions{Theme: &theme, KeepGap: true})
    if err != nil { return err }
    text, err := s.Snapshot()
    if err != nil { return err }
    fmt.Printf("%d columns, %d shortcuts\n%s\n", width, bar.Shown, text)
    return nil
}

func main() {
    for _, width := range []int{80, 23} {
        if err := preview(width); err != nil { log.Fatal(err) }
    }
}
```

At 80 columns the detail pane explains why Build 42 failed. At 23 columns the list keeps the status and the detail pane disappears. The three captions need 20 cells plus two gaps. With `KeepGap: true`, each gap needs at least two cells, so the lower-priority Help command drops out. Change 23 to 24 to bring Help back while keeping the single pane. This example only draws the commands.

### Show the shortcuts that did not fit

**New in 2.1.0.** Insert this block before `return nil` in `preview` above. At 23 columns it reuses `keys` to print every page of help, including the hidden F1 command. The guide clears its rectangle and shows full labels in declaration order.

```go
if bar.Shown < len(keys) {
    opts := tidal.HintGuideOptions{System: sys}
    for {
        page, err := s.HintGuide(s.Area(), keys, opts)
        if err != nil { return err }
        text, err := s.Snapshot()
        if err != nil { return err }
        fmt.Printf("Help %d–%d/%d\n%s\n", page.First.Item+1, page.End, page.Count, text)
        if page.PageDown == page.First { break }
        opts.First = page.PageDown
    }
}
```

F1 appears on both pages because the last page fills both rows. In an interactive view, draw one page per frame. Set `opts.First` to `page.Previous` or `page.Next` on arrow keys. Keep the requested position while resizing. A hidden pane has no visible rows and reports a zero position. Use `tidal.MeasureHintGuide(width, 0, keys, opts)` to get `TotalRows` before drawing in a smaller `Canvas`.

### Wrap shortcuts across rows

**New in 2.1.0.** Use the same `[]tidal.Hint` with `Surface.HintBar` or `Canvas.HintBar`. For
example, reserve up to four rows for a floating bar and disable Quit while
saving.

```go
func shortcuts(s *tidal.Surface, area tidal.Rect, saving bool) (tidal.HintBarLayout, error) {
    theme, err := tidal.ThemePreset(tidal.PresetHarbor)
    if err != nil { return tidal.HintBarLayout{}, err }
    save, quit := 1, 2
    opts := tidal.HintBarOptions{
        Variant: tidal.HintFloating, Primary: &save, Trailing: &quit,
        Theme: &theme, Wrap: true, KeepGap: true,
    }
    if saving { opts.Disabled = []int{quit} }
    bare := ""
    return s.HintBar(area, []tidal.Hint{
        {Key: "F1", Label: "Help"},
        {Key: "Enter", Label: "保存", Compact: &bare, Priority: 10},
        {Key: "Esc", Label: "Quit", Compact: &bare, Priority: 9},
    }, opts)
}
```

`tidal.MeasureHintBar(width, height, items, opts)` returns the same layout
for the clipped dimensions. Check `layout.Variant` for the actual style.
`HintFloating` needs three rows and `HintToolbar` needs two. Both fall back
to `HintKeycaps` in shorter areas. Other choices include `HintMinimal`
(the default) and `HintSegmented`. Padding surrounds the item. Keycaps
also pad the key before the label. Set `Padding: &zero`
to remove padding. An empty `Separator` string suppresses the default
separator. The separator counts toward the 1 MiB limit.

In this checkout, `KeepGap: true` keeps at least two cells between commands
on the same row. Set `Gap: 3` to require three. The bar can shorten labels,
wrap or omit lower-priority commands. By default the gap can shrink to one.

`Primary` accents Save's key and label without changing its fitting priority.
`Trailing` starts a right-aligned group at Quit and keeps earlier items on
the left, overriding `Alignment`. Both take pointers to zero-based indices.

Set `Reserve: []int{7}` when the first item changes between `P Play` and
`P Pause`. This keeps the next key still. Spare cells after Play are inert.
Use 0 or omit an entry for the natural width. If the preferred widths cannot
fit together with the visible text, the whole row uses natural widths.

Only the first `layout.Frame.Height` rows are cleared. Redraw the background
when a bar shrinks. For a surface, use
`i, ok := layout.Hit(mouseX-area.X, mouseY-area.Y)`. Coordinates in
`layout.Slots` are also relative to the area. Disabled items have no hit
target. Check the same condition in your keyboard handler. Set `Hovered`,
`Selected`, `Focused` and `Pressed` to pointers to input indices for feedback
without changing the layout.

For custom controls, use `style, err := theme.DesignStyle(tidal.RoleKeycap,
tidal.StateFocused|tidal.StatePressed)`. Pass zero for the resting style.
Styles include terminal attributes for monochrome output. Choose a palette
with `ThemePreset` (Default, Dusk, HighContrastDark, HighContrastLight,
Paper or Harbor), then edit the returned theme as needed.

### Bind shortcuts to one active pane

**New in 2.1.0.** Use one immutable table per pane or dialog. Build it when
the actions change, including when a save starts or finishes. The same
declarations supply keys, button labels and disabled state.

```go
func fileKeys(saving bool) (*tidal.Shortcuts[string], error) {
    bare := ""
    return tidal.NewShortcuts([]tidal.Shortcut[string]{
        {ID: "help", Key: tidal.Chord{Code: tidal.F1}, Label: "Help"},
        {ID: "save", Key: tidal.Chord{Rune: 's', Mods: tidal.Ctrl},
            Label: "Save", Compact: &bare, Priority: 9, Disabled: saving},
        {ID: "next", Key: tidal.Chord{Rune: 'n'}, Label: "Next", KeyboardOnly: true},
        {Reminder: true, Caption: "↑↓", Label: "Move"},
    })
}
```

- Call `keys, err := fileKeys(saving)` and check the error.
  Draw with `layout, err := keys.Draw(s, footer, tidal.HintBarOptions{})`.
  Keep the successful layout. For a [help page](#show-the-shortcuts-that-did-not-fit),
  use `keys.Hints()` and `tidal.HintGuideOptions{Disabled: keys.Disabled()}`.
- Let the focused editor handle input first. For an unhandled event,
  dispatch `id` only if `id, ok := keys.MatchUnhandled(event)` succeeds.
  Even a hidden command keeps its key. `Caption` changes only the legend.
  Matching uses the exact decoded case and modifiers. Pasted bytes never match.
- For a click, check that press and release both hit the same index with
  `layout.Hit(x-footer.X, y-footer.Y)` in surface coordinates. Dispatch only
  if `id, ok := keys.ActionAt(index)` succeeds. Drop any pending press on
  blur, resize, a layout change or a change of pane, dialog or target record.

### Make a hint clickable without moving focus

Set `PointerOnly` for actions that already have a keyboard shortcut. For
example, register Help alongside an input. Use the current clipped
one-row `footer` rectangle and stable nonzero IDs.

```go
items := []tidal.Hint{{Key: "F1", Label: "Help"}}
style := tidal.HintStyle{}
spans, err := tidal.MeasureHints(footer.Width, items, style)
if err != nil { return err }
help := footer
help.X += spans[0].X
help.Width = spans[0].Width
_, err = focus.Sync(s, []tidal.FocusRegion{
    {ID: inputID, Area: input},
    {ID: helpID, Area: help, PointerOnly: true, Capture: true},
}, false)
if err != nil { return err }
_, err = s.Hints(footer, items, style)
return err
```

In the event handler, check `focus.Confirmed()` immediately after
`r, err := focus.Handle(e)`. Show help when the confirmed ID is `helpID`
or when `!r.Consumed && e.Kind == tidal.Key && e.Code == tidal.F1 && e.Mods == 0`.
Keep F1 available even when Help no longer fits. Tab skips the hint,
and clicking it leaves typing and paste with the input. A change of keyboard
owner, a modal switch or a lost mouse button cancels the held click.

## Anchor a popup

Compute the anchor from **this draw's layout**, including after a resize.
Use absolute cells for both rectangles. When the menu is open, draw the
background and call this helper instead of syncing the background controls.

```go
const clearID tidal.FocusID = 3

func drawMenu(s *tidal.Surface, focus *tidal.FocusRouter, anchor tidal.Rect) error {
    popup, visible, err := tidal.PlacePopup(s.Area(), anchor, tidal.PopupOptions{
        Width: 16, Height: 1, Align: tidal.PopupEnd, Policy: tidal.PopupAround,
    })
    if err != nil { return err }
    if !visible || popup.Area.Width < 8 {
        _, err = focus.Sync(s, nil, true) // Keep the background blocked.
        return err
    }
    id, err := focus.Sync(s, []tidal.FocusRegion{
        {ID: clearID, Area: popup.Area, Modal: true},
    }, true)
    if err != nil { return err }
    return s.Button(popup.Area, "Clear", id == clearID, tidal.DefaultTheme())
}
```

By default placement tries below then above. `PopupAround` also tries the
other two sides. `PopupFixedSide` stays on the requested side. The largest
visible area wins, with earlier sides winning ties. The result includes
the actual `Side`. No space or a hidden anchor gives `visible == false`.

The app owns dismissal. On Esc or activation, close the menu, consume the
event and redraw with the background regions and `modal=false`. For an
outside left press in this one-button menu, `id, err := focus.Hit(e.X, e.Y)`
returns zero on a miss. For a menu with padding, check its painted rectangle
too. `Hit` ignores capture and leaves focus unchanged. Continue routing
events through `Handle` for activation and drags.

## Edit a multiline draft

Create a [TextArea](textarea.go) with `draft, err := tidal.NewTextArea("", 64<<10)`.
Check the error and defer `draft.Close()`. In `Draw`, call
`draft.Draw(s, area, focused, tidal.DefaultTheme())` and return its error.
The focused editor places the terminal’s hidden cursor at the painted caret
for input methods. Forward events to `draft.Handle(e)`, including the whole
sequence from `PasteBegin` through `PasteEnd`. If routing drops the end
event, call `draft.CancelPaste()` to abandon the unfinished paste without
changing the selection, text or undo history.

The v2.0.0 SDK provides [`Field.Submission`](#add-a-setting-and-validate-before-saving) for single-line input.

**New in 2.1.0.** For a Send button or Ctrl+S in a multiline editor, use `TextArea.Submission`. An empty
draft is valid. Use `Text` or `TextWithRevision` for autosave at any time.

```go
func sendDraft(draft *tidal.TextArea, send func(string) error) error {
    text, ok, err := draft.Submission()
    if err != nil { return err }
    if !ok { return nil } // Stay in the editor.
    return send(text)
}
```

`SubmissionState()` distinguishes `SubmitReady`, `SubmitPendingPaste` and
`SubmitRejected` before the next draw. A cancelled paste counts as a rejection.
A successful edit or `Set` clears it. Compose also offers F2 Keep, which calls
`draft.AcknowledgeRejection()` and leaves sending to a separate Ctrl+S.
Acknowledgement never ends a pending paste or marks the draft saved.

### Grow a draft as you type

Enable soft wrapping once with `draft.SetWrap(tidal.WrapWord)` and check the
returned error. On each draw, measure the draft at the available width.
This example lets the editor grow to five rows.

```go
func drawDraft(draft *tidal.TextArea, s *tidal.Surface) error {
    width, available := s.Size()
    if available > 5 {
        available = 5
    }
    rows, err := draft.HeightForWidth(width, available)
    if err != nil { return err }
    area := tidal.Rect{Width: width, Height: rows}
    return draft.Draw(s, area, true, tidal.DefaultTheme())
}
```

`WrapWord` prefers breaks after ASCII spaces and tabs, falling back to
grapheme boundaries for long words. `WrapGlyph` breaks at grapheme boundaries
throughout. `WrapProse` also looks for East Asian breaks. At four cells
`海辺。明日` wraps to `海`, `辺。` and `明日`, plus a row for the caret.
All modes preserve whitespace and line endings. Read the mode with
`draft.Wrap()`. It survives `Set`. Use `SetWrap(tidal.WrapNone)` to restore
the default horizontal scrolling.

Measure at 0 to 8,192 cells wide. A zero width or cap gives zero rows.
Use `math.MaxUint32` for the full height. A completely filled final row needs
another row for the caret. Measuring leaves the viewport unchanged.
Redraw after a mode change before handling mouse input. Up, Down and the
Page keys follow the drawn rows. Home, End, `MoveTo` and `State` use logical
lines. Selection offsets still count UTF-8 bytes.

### Paste clipboard bytes

If your host already has a paste as bytes, deliver it once with `Paste`.
Skip the event sequence for that payload.

```go
func pasteDraft(draft *tidal.TextArea, data []byte, truncated bool) error {
    kind, err := draft.Paste(data, truncated)
    if err != nil { return err }
    if kind == tidal.EditRejected {
        return fmt.Errorf("paste rejected, draft unchanged")
    }
    return nil
}
```

Pass `truncated=true` if the host dropped any bytes. Truncated, invalid or
oversized input leaves the text and selection intact. A complete empty paste
returns `EditIgnored`. A successful replacement returns `EditEdited`, keeps
CRLF and converts bare CR to LF. Ctrl+Z undoes the whole replacement and
Ctrl+Y redoes it. For literal text, `Insert` rejects bare CR.

In `Field`, `Picker` queries and `TextArea`, hold Ctrl or Alt with Left or
Right to move by word. Add Shift to select. With Backspace or Delete the
same modifiers delete to a word boundary. For example, Ctrl+Backspace at
the end of `東京　大阪` removes `大阪` if the terminal reports Ctrl.
An ordinary Backspace removes only `阪`.

### Count editing units and terminal columns

`tidal.Graphemes("क्षि海")` returns `[]string{"क्षि", "海"}` and a nil error.
It splits up to 1 MiB into Unicode 17 extended grapheme clusters. Each
malformed UTF-8 byte is returned separately. The substrings share the
input’s storage.

`Field` and `TextArea` move and delete by cluster. One Backspace removes
all of `क्षि`, including the spacing vowel sign. In a multiline draft,
CRLF also forms one editing unit. Use `tidal.Width` for terminal columns,
where `海` occupies two cells, and `len(text)` for UTF-8 byte offsets.

### Save a draft while editing continues

Use `dirty, err := draft.Modified()` for a save indicator. It compares the
current revision to the last saved revision without copying text. Undo and
redo restore earlier revisions. A new editor starts clean.

1. Capture `text, revision, err := draft.TextWithRevision()`. Check the error,
   then pass the string and token to your writer. Serialize writes per file.
2. After a successful write, call `draft.MarkSaved(revision)` with that token.
   Check the error. Later edits stay modified. A failed write needs no call.
3. `draft.Set(text)` starts a new clean document. A late acknowledgement from
   the previous document returns `tidal.ErrRange`. Tokens belong to one live
   editor. Use `draft.Revision()` to read just the token.

### Select a search result

`draft.Find` searches after the current selection without copying the draft.
The zero-value options search for an exact match, wrapping once. Set
`Backward` to search before the selection with the caret on the left, or
`NoWrap` to stop at the edge. A miss or empty query keeps the old selection.

```go
func selectMatch(draft *tidal.TextArea, query string) (string, error) {
    found, err := draft.Find(query, tidal.SearchOptions{IgnoreCase: true})
    if err != nil || !found { return "", err }
    return draft.SelectedText()
}
```

Searching for `373 k` in `Boiling point: 373 K` with these options selects
`373 K`. Only after a hit, call `draft.Insert("373 K")` to replace the
selection in one edit. Keep search and replacement on the UI goroutine.
Queries may contain up to 512 UTF-8 bytes.

If you already have byte offsets, both `Field` and `TextArea` accept
`SelectBytes(start, end)`. For example, pass both offsets returned by
`tidal.Find(label, query)` since a folded match may differ in byte length.
Use `SelectBytes(end, start)` to leave the caret at the beginning.
Selections expand to whole grapheme clusters, including CRLF. Equal offsets
place the caret at the left boundary. An offset inside a UTF-8 encoding or
outside the text returns `ErrRange` without changing the selection.

For a line and display column, use `draft.MoveTo(row, column, false)`.
Both count from zero. Pass `true` to extend from the current anchor.
Columns inside a tab or a grapheme cluster snap left. Use `math.MaxInt` as the
column to jump to the end of a line.

## Filter a changing list

Use [Field](field.go) for a single editable line and [FilterIndex](filter.go)
for labels that correspond to your own rows. Keep both on the app model.
Here a new query selects the first result. Appending rows keeps the current
selection because matches stay in source order.

```go
type search struct {
    field   *tidal.Field
    index   tidal.FilterIndex
    list    tidal.VirtualList
    labels  []string
    query   string
    matches []uint32
    batch   []uint32
}

func (m *search) refresh() error {
    query, err := m.field.Text()
    if err != nil { return err }
    matches, err := m.index.Filter(query, m.matches)
    if err != nil { return err }
    m.query, m.matches = query, matches
    m.list.SetLen(len(matches))
    m.list.Select(0)
    return nil
}

func (m *search) add(labels []string) error {
    first := m.index.Len()
    if err := m.index.Append(labels...); err != nil { return err }
    m.labels = append(m.labels, labels...)
    batch, err := m.index.FilterFrom(m.query, first, m.batch)
    if err != nil { return err }
    m.batch = batch
    m.matches = append(m.matches, batch...)
    m.list.SetLen(len(m.matches))
    return nil
}
```

1. Create `field, err := tidal.NewField("", tidal.MaxQueryBytes)`. Check the
   error, defer `field.Close()`, then create `m := &search{field: field}`.
   Call `m.add` with the initial labels and again from `Wake` when a
   [worker](#deliver-work-to-the-ui) publishes a batch.
2. Draw `m.field.Draw(s, header, "Filter", true, theme)` and check the error.
   Draw the list below it. For each visible result `i`, read
   `m.labels[m.matches[i]]`. Keep filtering out of `Draw`. At two rows,
   give the second row to the list before adding a footer. When only the
   field fits, pass `tidal.Rect{}` to `m.list.Draw` to disable activation.
   Redraw after resizing to restore clicks and activation. Changing the
   selection or length during a row callback aborts the draw with
   `tidal.ErrListStale`.
3. Send input to `kind, err := m.field.Handle(e)`. Check the error first.
   On `FieldEdited`, call `m.refresh()` and redraw. Redraw on
   `FieldMoved`. For `FieldIgnored`, let `m.list.Handle(e)` process
   navigation. Forward the entire bracketed paste to the same field.
4. Route Enter through the field even when the list has focus. Only on
   `FieldSubmitted`, check `i, ok := m.list.ActivationIndex()` and use
   `m.matches[i]` as the original row index when `ok`. Show an error on
   `FieldRejected`. Rejected edits preserve the old value and block
   submission until a successful edit, a successful `Set`, or Esc.
   Esc returns `FieldCancelled` and keeps the text.

Call `SetLen` whenever the results change, even if the count stays the same,
and request a redraw. In a visible list, typing, Down and Enter can all work
in one input batch. A left press on stale results blocks activation until
the next successful draw. Use `Selected()` for previews.

`Filter` searches the packed labels in one native call. Pass nil for a fresh
result or reuse the previous slice. `total, err := m.index.FilterInto(query, dst)`
writes up to `len(dst)` original indices and returns the full count. Pass
nil to count only.

For an unchanged query, `FilterFrom` scans only rows starting at `first`
and keeps the original indices. `FilterFromInto(query, first, dst)` writes
to a fixed buffer and returns the total number of matches in that suffix.
Use the old **row count** as `first`, even when only a few rows matched.
Keep the append and search together on the UI goroutine. After a query
change or `Reset(labels...)`, refresh the full result. `Reset()` empties
the index. Keep the index in place after its first use. It needs no `Close`.

For highlighting, `start, end, ok, err := tidal.Find(label, query)` returns
the first match as a byte range **in the label**. For example, searching
`"海Kſ"` for `"ks"` yields `label[3:8]`. Simple Unicode 17.0.0 case folding
keeps `ß` distinct from `ss` and does no normalization. Empty queries match
every row. Queries accept up to 512 valid UTF-8 bytes. The index holds
up to 1,048,576 labels and 64 MiB of data including embedded NULs and
newlines. Invalid label bytes never match. Use display-safe labels when
showing arbitrary records.

## Show a virtual grid of cards

For a launcher or contact sheet, store a `tidal.Tiles` snapshot, a scroll
anchor (`first`) and a selected index on your model. Use the absolute
bounds from the current draw. The layout keeps no per-item data, so you
only fetch labels or thumbnails for the visible range.

```go
func (m *model) drawCards(s *tidal.Surface, area tidal.Rect) error {
    page, err := tidal.LayoutTiles(area, len(m.labels), tidal.TileOptions{
        MinWidth: 14, MinHeight: 3, GapX: 1, GapY: 1,
        First: m.first, Reveal: &m.selected,
    })
    if err != nil {
        return err
    }
    theme := tidal.DefaultTheme()
    for i := page.First(); i < page.End(); i++ {
        card, _ := page.Rect(i) // Every index in this range is visible.
        if err := s.Button(card, m.labels[i], i == m.selected, theme); err != nil {
            return err
        }
    }
    m.tiles = page
    if page.Rows() > 0 {
        m.first = page.First()
    }
    return nil
}
```

For an unmodified navigation key, use `next, ok := m.tiles.Step(m.selected, e.Code)`.
For a pointer press, use `next, ok := m.tiles.Hit(e.X, e.Y)` with absolute
cell coordinates. If `ok`, set `m.selected = next` and request a redraw.
`Step` works beyond the current page. Passing `Reveal` scrolls the selection
into view. Leave it nil to scroll independently. If the data changes, update
the selection and repaint before using the snapshot for more input.

## Select cells in a data grid

Keep your rows in Go. [DataGrid](grid.go) asks for just the visible cells
and paints them in one native batch. Try this as `main.go` in a module
[using the package](#add-tidal-to-an-existing-module). Move with the arrows,
extend a selection with Shift, or drag across cells. Click a header or
press `s` to sort. Enter prints the active job's ID. Esc cancels a drag,
collapses a range or exits.

```go
package main

import (
    "fmt"
    "log"
    "sort"

    tidal "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

type queue struct {
    grid *tidal.DataGrid
    rows [][3]string
    chosen string
    err error
}

func (q *queue) Draw(s *tidal.Surface) error {
    return q.grid.Draw(s, s.Area(), []string{"ID", "Job", "Status"},
        func(row, col int) (string, error) { return q.rows[row][col], nil },
        tidal.GridOptions{Focused: true})
}

func (q *queue) Event(e tidal.Event) tidal.Action {
    result, err := q.grid.Handle(e)
    if err != nil { q.err = err; return tidal.Quit }
    switch result.Kind {
    case tidal.GridActivate:
        q.chosen = q.rows[result.Row][0]
        return tidal.Quit
    case tidal.GridSort:
        sort.SliceStable(q.rows, func(i, j int) bool {
            a, b := q.rows[i][result.Column], q.rows[j][result.Column]
            if result.Order == tidal.GridDescending { return a > b }
            return a < b
        })
        if q.err = q.grid.SetRows(len(q.rows)); q.err != nil { return tidal.Quit }
        if q.err = q.grid.SetSort(result.Column, result.Order); q.err != nil { return tidal.Quit }
    case tidal.GridIgnored:
        if e.Kind == tidal.Key && e.Code == tidal.Escape { return tidal.Quit }
        return tidal.Ignore
    }
    return tidal.Redraw
}

func run() error {
    rows := [][3]string{{"a1", "Test", "Ready"}, {"b2", "Build", "Running"}, {"c3", "Ship", "Waiting"}}
    g, err := tidal.NewDataGrid(len(rows), []int{6, 16, 12}, 1)
    if err != nil { return err }
    defer g.Close()

    q := &queue{grid: g, rows: rows}
    opts := tidal.Options{Mouse: true, Terminal: tidal.TerminalOptions{ControllingTTY: true}}
    if err := tidal.RunCLI(q, opts); err != nil { return err }
    if q.err != nil { return q.err }
    if q.chosen != "" { _, err = fmt.Println(q.chosen) }
    return err
}

func main() {
    if err := run(); err != nil { log.Fatal(err) }
}
```

- **Selection.** `state, err := g.State()` gives zero-based bounds. Use
  `rows[state.RowStart:state.RowEnd]` and slice each row from
  `state.ColumnStart` up to `state.ColumnEnd`. Both ranges are empty
  when there are no rows. Use `g.Select(row, col, false)` to move and
  `g.Select(endRow, endCol, true)` to extend to an inclusive endpoint.
- **Sorting and updates.** The example keeps the active position when
  reordering. To follow an ID, find it again and call `Select` after
  `SetRows`. Call `SetRows` on every replacement, even at the same length.
  A click on stale content blocks activation until the next successful
  paint. Call `SetSort` only after applying the requested order.
- **Live rows.** In `Wake`, if every old row keeps its index, check
  `g.AppendRows(len(batch))`, append the batch to your Go slice and redraw.
  This preserves the selection, sort indicator and any drag. New rows
  become clickable after painting. If sorting inserts rows in the middle,
  rebuild the order and use `SetRows` instead.
- **Columns.** Supply 1–256 widths in cells (1–8,192 each, excluding
  separators). The last constructor argument pins leading columns while
  space permits. Drag a header separator or press Alt+Left/Right.
  `GridResized` reports the new width. For right-aligned numbers pass
  `GridOptions.Alignments` with one entry per logical column.
- **Drawing.** Keep records stable during the draw. Visible labels including
  headers can total up to 16 MiB. A provider error skips the batch and
  leaves pointer targets inactive. For custom drawing use
  `g.WithLayout(s, area, func(f tidal.GridFrame) error { ... })`.
  Iterate `f.Spans` for each row in `[f.First, f.End)`. Return nil after
  painting to enable clicks. The callback can read state and draw on
  the surface. Nested draws on the same grid return `ErrGridBusy`.

### Confirm only a visible grid cell

**New in 2.1.0.** To require a visible job before printing its ID, insert
this check just before `q.chosen = q.rows[result.Row][0]` in the
`GridActivate` case above. If the cursor has moved off screen, the first
Enter asks for a redraw. Press Enter again to confirm the visible row.

```go
_, visible, err := q.grid.CursorBounds()
if err != nil { q.err = err; return tidal.Quit }
if !visible { return tidal.Redraw }
```

For a popup, keep the first return value as the anchor. It is the current
cell's clipped rectangle in absolute surface coordinates, including cells
in frozen columns. Redraw after resizing. The check uses the last committed
layout and cannot confirm delivery to a terminal.

Enter works before the first layout, when `visible` is still false.
After `SetRows` replaces painted records, an explicit keyboard move or a
successful redraw restores activation. Once `Draw` or `WithLayout` starts a
layout, Enter waits for a successful commit with the cursor in view.
An aborted draw or a hidden grid keeps activation blocked.

### Route a grid alongside other controls

Register the grid with `Capture: true`. Forward each event targeted at the
grid to `g.Handle(e)` **before** checking for loss of capture. A normal
release drops capture and commits a column resize in that order.

After routing and after each `Sync`, call this helper. Redraw if it reports
a rollback. In particular a drag that loses its target during a layout
change must not leave a temporary column width behind.

```go
func checkDrag(g *tidal.DataGrid, focus *tidal.FocusRouter, id tidal.FocusID) (bool, error) {
    owner, err := focus.Captured()
    if err != nil || owner == id { return false, err }
    return g.CancelDrag() // A no-op if the grid has already committed.
}
```

## Build a theme from three colors

Call `ThemeFromColors` when the palette changes. It keeps the background
and adjusts the foreground and accent as needed for RGB and xterm indexed
output. Pass the resulting theme to controls, Markdown and `DiffView.Draw`.

```go
theme, err := tidal.ThemeFromColors(0xffffff, 0x333333, 0x007acc, true)
if err != nil { return err }
_, err = s.Markdown(s.Area(), "# Status\nBuild complete", 0, theme)
return err
```

The last argument requests high contrast. It raises the text minimum from
4.5:1 to 7:1 on both ordinary and selected backgrounds. Invalid RGB values
and impossible combinations such as high contrast on `0x808080` return
`tidal.ErrRange`. Use `tidal.HighContrastLight()` or `tidal.HighContrastDark()`
for a ready-made fallback.

### Preview a palette in indexed mode

Use `OKLCHFromRGB` to adjust hue in degrees while keeping perceptual
lightness. Compare the result with the standard xterm color that the
`Indexed` renderer would request.

```go
swatch, err := tidal.OKLCHFromRGB(0x69e1e5)
if err != nil { return err }
swatch.H += 30
rgb := swatch.RGB()
index, mapped, err := tidal.IndexedColor(rgb)
if err != nil { return err }
label := fmt.Sprintf("#%06x → xterm %d (#%06x)", rgb, index, mapped)
return s.Label(s.Area(), label, tidal.AlignLeft, tidal.DefaultTheme())
```

`swatch.InGamut()` tests the requested color before `RGB()` reduces
chroma to fit sRGB. For a slider, use `tidal.MaxChroma(swatch.L, swatch.H)`
as the end of the continuous range starting at gray. Some blues fit beyond
that first boundary. Use `ContrastRatio` to check text against its background.

## Color a reading and scroll its details

Build a palette once with `scale, err := tidal.ColorScale([]tidal.Color{0x183454, 0xffcd68}, 101)`.
Check the error and keep the scale on your model. For a load from 0 to 100,
pass `scale[load]` to the drawing helper on a cleared surface.

```go
func drawLoad(s *tidal.Surface, bg tidal.Color, mode tidal.Mode, label, details string, first int) error {
    fg, err := tidal.Ink(bg, 0, 0xffffff, mode)
    if err != nil { return err }
    if _, err := s.Text(0, 0, label, tidal.Style{FG: fg, BG: bg, Attrs: tidal.Bold}); err != nil {
        return err
    }
    w, h := s.Size()
    pane := tidal.Rect{Y: 1, Width: w, Height: h-1}
    _, err = s.WrappedText(pane, details, first, tidal.WrapWord, tidal.Style{FG: 0xffffff})
    return err
}
```

`ColorScale` interpolates 1–256 RGB stops in OKLab. Use the display mode
when choosing ink. `ContrastRatio(fg, bg, mode)` returns a ratio, a known
flag and an error. In `Mono` the ratio is unknown and `Ink` returns the
first foreground. Always include a text label.

`first` counts wrapped rows from zero. Measure the full height with
`tidal.WrappedHeight(details, w, tidal.MaxText, tidal.WrapWord)` at the
clipped width. For code, use `WrapGlyph` for both calls to preserve indentation.
Both accept up to 1 MiB of UTF-8. Unused cells keep their previous contents.

For mixed prose, pass `tidal.WrapProse` to both calls or to `NewDocument`
and `Reflow`. It follows `WrapWord` for spaces and avoids breaks after
opening brackets or before common closing punctuation and small kana
when possible. At six cells, `海「空」へ` wraps to `海`, `「空」` and `へ`.

## Search and scroll a document

For a long read-only pane, create a [Document](document.go) once with
`doc, err := tidal.NewDocument(text, pane.Width, tidal.WrapWord)` and defer
`doc.Close()` after checking the error. Store selections, links and search
results as half-open UTF-8 byte ranges. They survive `doc.Reflow(width, wrap)`
on resize. A width of zero hides the pane and keeps search available.

```go
func showMatch(s *tidal.Surface, pane tidal.Rect, doc *tidal.Document, query string) error {
    matches, err := doc.Find(query, 0, 1)
    if err != nil { return err }
    first := 0
    var mark *tidal.DocumentSpan
    if len(matches) > 0 {
        m := matches[0]
        row, _, ok, err := doc.Locate(m.Start)
        if err != nil || !ok { return err }
        first = row
        mark = &tidal.DocumentSpan{Start: m.Start, End: m.End,
            Style: tidal.Style{FG: 0x101820, BG: 0xffda78}}
    }
    _, err = doc.Draw(s, pane, first, tidal.Style{FG: 0xe6edf3}, mark)
    return err
}
```

Clear the pane before drawing. `Draw` clips without rewrapping. Use
`doc.Rows()` for the scroll range and `doc.Hit(x-pane.X, first+y-pane.Y)`
inside the pane to read a glyph's range and tag. `SetSpans` assigns styles
and tags to sorted, non-overlapping ranges. A temporary highlight preserves
the tag. `FindInto` fills a reusable slice with up to 4,096 exact matches.
Resume at the last match's `End`. `SelectedText(anchor, cursor)` copies
whole glyphs and original line breaks even for a backwards selection.

## Clip a custom control

Give a component a `Canvas` with its own origin. On an 11-column surface
this draws `ReadPreview`. The four-column status cannot overwrite Preview.

```go
func drawStatus(s *tidal.Surface) error {
    theme := tidal.DefaultTheme()
    style := tidal.Style{FG: theme.FG, BG: theme.BG}
    if _, err := s.Text(4, 0, "Preview", style); err != nil { return err }
    status, err := s.View(tidal.Rect{Width: 4, Height: 1})
    if err != nil { return err }
    if _, err := status.Text(0, 0, "Ready 🌊", style); err != nil { return err }
    return status.Restyle(status.Area(), tidal.StylePatch{
        BG: &theme.Accent, Opacity: 48, Add: tidal.Bold,
    })
}
```

`view.View(localRect)` and `view.Inset(dx, dy)` return clipped children.
Use `view.Area()` for local drawing and `view.Bounds()` for absolute hit
regions. Empty views draw nothing. Recreate views on each draw. Resizing to
a different size or closing the surface invalidates all copies with
`ErrClosed`. There is no separate canvas to close.

`Surface.Restyle` uses absolute coordinates. Both forms skip incomplete wide
glyphs and preserve the text cursor. Omit either color to keep it. Set
`Opacity` to 255 for replacement or 0 for attributes alone. Draw the base
again before repeating a translucent patch. As with surface drawing,
replacing one half of an existing wide glyph with new text clears its
other half to a space, even across a view edge.

### Draw text inside a custom pane

`Paragraph`, `WrappedText` and `Markdown` wrap at the clipped width.
For a subrectangle, create a child with `pane.View(area)` and pass
`child.Area().Width` to `tidal.WrappedHeight`. For styled logs, use
`pane.ANSILine` and measure with `tidal.ANSIWidth` using the same tab stop.

`DrawDocument` keeps the existing row index. To keep a clickable link
aligned after resizing, reflow at the clipped width before drawing.
A temporary highlight preserves the link's tag.

```go
func drawPage(pane tidal.Canvas, doc *tidal.Document, first int, mark *tidal.DocumentSpan) error {
    r := pane.Area()
    if err := doc.Reflow(r.Width, tidal.WrapProse); err != nil { return err }
    style := tidal.Style{FG: 0xe6edf3}
    if err := pane.Fill(0, 0, r.Width, r.Height, ' ', style); err != nil { return err }
    _, err := pane.DrawDocument(r, doc, first, style, mark)
    return err
}
```

Save `b := pane.Bounds()` and `first` from that frame. For a screen click
`(x, y)` inside `b`, call `doc.Hit(x-b.X, first+(y-b.Y))`. Check `ok`
before reading the tag. A click on either cell of a wide character
returns the same byte range.

## Cache a pane as a layer

For a short help page, draw once into an offscreen grid sized for the
content, then scroll by copying visible rows. Choose a row budget that
fits the page. Text below that grid is clipped.

```go
func buildHelp(width, rows int, page string) (*tidal.Layer, error) {
    grid, err := tidal.New(width, rows)
    if err != nil { return nil, err }
    defer grid.Close()

    theme := tidal.DefaultTheme()
    if err := grid.Clear(theme.BG); err != nil { return nil, err }
    if _, err := grid.Markdown(grid.Area(), page, 0, theme); err != nil {
        return nil, err
    }
    return grid.CaptureLayer(grid.Area())
}
```

Keep the layer on the model. In `Draw`, clear the pane and call
`s.DrawLayer(pane, help, tidal.LayerOptions{SourceY: firstRow})`.
Offsets start at zero within the captured cells. Check `help.Size()` to
limit scrolling. Rebuild when the width, content or theme changes and
call `Close` on the replaced layer and on the last one at shutdown.

- `Surface` and `Canvas` both support `CaptureLayer` and `DrawLayer`.
  A layer owns its cells even after the original surface closes. Copies
  share one lifetime. Empty captures are valid.
- Drawing skips partial wide glyphs and keeps the destination text cursor.
  For a transparent overlay, `SkipSpaces: true` skips even colored spaces.
  Spaces with combining marks still draw.
- Capture cell content before placing high-resolution images. An overlapping
  pending image or an allocation failure returns `tidal.ErrLayerCapture`.

## Display a log line and inspect cells

Use `Text` or `TextN` for ordinary text. For output from a command that
includes ANSI styling, `ANSILine` interprets SGR colors and attributes,
expands tabs and stops at the first LF. This example shows one row of a
log viewer that accepts untrusted input.

```go
func drawLog(s *tidal.Surface, line string, scroll int) error {
    opts := tidal.ANSIOptions{
        Style:  tidal.Style{FG: 0xe6edf3, BG: 0x101820},
        Colors: tidal.ANSIPlain,
        Scroll: scroll,
    }
    columns, _ := s.Size()
    _, err := s.ANSILine(0, 0, columns, line, opts)
    return err
}
```

**Treat styling as visually untrusted.** Commands such as cursor movement,
clipboard writes and hyperlink targets are discarded. The visible link label
remains. No input escapes are sent to the terminal, but colors can still
hide or misrepresent text. Use `ANSIPlain` and your own contrasting base
style for untrusted logs. The default `ANSIAll` accepts colors and attributes.
`ANSIForeground` preserves the base background and reverse attribute, useful
for selected rows. A reset restores the base style.

- Use `width, err := tidal.ANSIWidth(line, opts.TabStop)` for the full width
  before clipping. Both functions take up to 1 MiB including control bytes.
  A zero `TabStop` means four cells. Set `1` for single-column tabs.
- `Scroll`, the column limit and both return counts are in cells. A clipped
  half of a wide glyph becomes a styled space. Clear stale rows before
  drawing shorter lines. Each call starts with the supplied style.

### Pan to a match in a long log line

With the matching native build from this checkout, prepare an immutable
line once. Keep it across frames and reuse the match until the query changes.
This example draws the start and the match on two rows of a 5 × 2 surface.
The tab puts 東京 at columns 4 through 7. The two rows read `ok  …` and `東京…`.

```go
func showLogMatch(s *tidal.Surface) error {
    line, err := tidal.NewIndexedANSILine("ok\t東\x1b[31m京\x1b[0mOK", 4)
    if err != nil { return err }
    defer line.Close()

    opts := tidal.IndexedANSIOptions{
        Style: tidal.Style{FG: 0xe6edf3, BG: 0x101820},
        Colors: tidal.ANSIPlain, Ellipsis: true,
    }
    if _, err := s.IndexedANSILine(0, 0, 5, line, opts); err != nil { return err }
    start, end, ok, err := line.Find("東京")
    if err != nil || !ok { return err }
    opts.Scroll = start
    opts.Highlight = &tidal.ANSIHighlight{Start: start, End: end}
    _, err = s.IndexedANSILine(0, 1, 5, line, opts)
    return err
}
```

Use `line.FindWithOptions("ok", tidal.ANSIFindOptions{Backward: true})` for the last match. In the example that selects the final `OK`. Add `CaseSensitive: true` to select the first lowercase `ok` instead.

`Width` and `Find` work without a surface. The index copies the bytes before
the first LF. The full input must fit 1 MiB. `Find` accepts up to 512 UTF-8
bytes, folds case, skips hidden links and matches across style changes.
An empty query returns no match. Keep the half-open display columns as
returned when you change `Scroll`. Set `ANSIHighlight.Style` to override the
default swapped base colors. A clipped `Canvas` supports the same call.
Close the index once when discarding the line. Copies share its lifetime.

### Check a caret without taking a snapshot

On a `Surface` or `TestScreen`, call `cell, ok, err := s.CellAt(x, y)`.
In a test, run `Step` first to paint pending changes. Inspection leaves the
next diff untouched. An off-grid coordinate or pending high-resolution
image returns `ok == false`. The first cell of `海` has width two and
`cell.Text() == "海"`. Its continuation has width zero, empty text and
the same style. `cell.Style` contains the original RGB and attributes even
in mono mode. Inspect `cell.Runes` directly to avoid converting to a string.

`x, y, ok, err := s.TextCursor()` reads the requested text input position
in absolute cells. Focused editors set this for input method editors (IMEs).
For a custom field, call `s.SetTextCursor(x, y)` after clearing the grid
and check the error. Paint the visible caret separately. Inline sessions
honor only row zero. `s.ClearTextCursor()`, clearing the grid and resizing
to new dimensions all remove the request. See the
[headless editor test](cells_test.go) for a caret after a wide character.

## Draw images in terminal cells

Use [Surface.DrawRGB](image.go) with the core library alone. Supply exactly three bytes per pixel (red, green, blue) in row order, without row padding. For example, this `Draw` method reserves one row for a label and fills the remaining cells with a two-by-two image.

```go
func (m *model) Draw(s *tidal.Surface) error {
    rgb := []byte{
        12, 27, 55,  39, 94, 153,
        32, 88, 99,  81, 221, 195,
    }
    width, height := s.Size()
    pane := tidal.Rect{Y: 1, Width: width, Height: height - 1}
    if err := s.DrawRGB(pane, rgb, 2, 2, tidal.ImageOptions{Fit: tidal.ImageStretch}); err != nil {
        return err
    }
    _, err := s.Text(0, 0, "Palette", tidal.Style{FG: 0xffffff})
    return err
}
```

`DrawRGB` borrows the bytes until the call returns. Source axes are 1–8192 pixels, with a maximum of 16,777,216 pixels. The renderer clips the destination to the grid before fitting the image. The result participates in ordinary frame diffing.

Inside a custom control, pass the same local rectangle to `canvas.MeasureImage(area)` and `canvas.DrawRGB(area, rgb, w, h, opts)`. Both clip to the canvas before fitting. A fully clipped rectangle returns `ok=false` and draws nothing. With `tidal_pixels`, use `image.DrawToCanvas(canvas, area, opts)` to avoid copying RGB into Go.

- `ImageOptions{}` preserves aspect ratio, pads with black and samples four quadrants per cell. Use `Background` for a different padding color. Set `Fit` to `ImageCover` for a centered crop or `ImageStretch` to fill without cropping.
- Set `Mode` to `ImageHalf` for two vertical samples per cell, or `ImageMono` for ASCII luminance. Calling `s.SetMode(tidal.Mono)` before drawing forces the latter, including when `Run` selects monochrome for `NO_COLOR`.

### Mix high-resolution images and cell widgets

By default, `Run` and `RunContext` use ordinary cells. To allow embedded graphics for `DrawRGB` and `PixelSurface.DrawTo`, add one method to your app. This works with the core library alone for packed RGB input.

```go
func (*model) ImageProtocol() tidal.ImageProtocol {
    return tidal.ImagesAuto
}
```

The app loop reads this setting once at startup. `ImagesAuto` uses the Kitty graphics protocol on recognized local Kitty and Ghostty terminals. It falls back to cells over SSH, in multiplexers, on unknown terminals, in inline sessions and with `ControllingTTY`. To always use cells, omit the method or return `ImagesCells`.

To request a protocol explicitly, return `ImagesKitty` or `ImagesSixel` only on a known compatible terminal. Both require full-screen standard input and output. Using either with inline rows or `ControllingTTY` returns `ErrRange` before opening the terminal.

**SIXEL is opt-in.** `ImagesAuto` never selects it. Use a terminal with private color registers, cursor-relative graphics and text erasure. On Linux and macOS, `ImagesSixel` uses the window dimensions from `TIOCGWINSZ`. Without an exact grid of 1 to 256 whole pixels per cell on each axis, the runtime uses cells. Windows also uses cells by default.

Some terminals include a border in the reported window size. If you know the exact cell size **excluding borders**, supply it in pixels. This also works on a known SIXEL-compatible Windows console.

```go
func (*model) ImageProtocol() tidal.ImageProtocol { return tidal.ImagesSixel }
func (*model) SixelCell() (width, height int)     { return 12, 24 }
```

The app loop reads `SixelCell` once. Restart with updated values after a font or zoom change. Omit the method to use measurement. Returning dimensions outside 1..256 or implementing the method with any protocol other than `ImagesSixel` returns `ErrRange`. A grid exceeding 65,535 pixels on either axis falls back to cells.

Leave at least six pixels between the bottom of a SIXEL pane and the bottom of the terminal to avoid scrolling. A row of labels usually provides enough room. Panes too close to the bottom, larger than 4,096 pixels on either axis or over 1,048,576 pixels total use cells.

Draw each image on every frame you want it visible. The runtime manages up to eight pixel panes, copies borrowed inputs during the draw call and removes retired images. Extra images and monochrome output use cells.

Draw menus and labels after the image. A partly covered pane can keep its visible pixels if the runtime can divide the exposed area into at most 16 rectangles. Each cell must span a whole number of pixels on both axes of the transferred bitmap. Otherwise the exposed area uses cells. With Kitty, moving a menu alone can update placements without uploading cached RGB tiles again.

Let the app loop present the frame. `Snapshot` and `SnapshotSVG` preview queued images as cells, preserving both the graphics and the next ANSI diff. Standalone `Render` resolves the panes to cells for that frame. `TestScreen` always uses cells.

Test screens start in RGB regardless of `NO_COLOR`. Call `screen.SetMode(tidal.Mono)` before `screen.Step(0)` to check the ASCII fallback in a snapshot. Switching back to `tidal.RGB` or `tidal.Indexed` requests another draw.

### Size a chart to the visible pane

Call `size, ok, err := s.MeasureImage(area)` in `Draw` after choosing the color mode. This core method works without build tags. It measures the intersection with the current grid. Check the error, then skip the image when `ok` is false. Measuring leaves the frame unchanged.

- `Width` and `Height` describe the target in pixels. `Kind` is `PaneMeasured` for terminal pixel dimensions or an explicit `SixelCell` size. `PaneEstimated` uses 8×16 pixels per cell. `PaneCells` uses the same nominal size for cell output, including headless screens and mono mode. Presentation can still fall back to cells.
- Allocate **`RasterWidth` by `RasterHeight`** for generated artwork. Pixel targets start at the target size, cell targets at four samples across and eight down per cell. Both scale down proportionally to at most 4,096 per axis and 1,048,576 pixels total.

With `tidal_pixels`, keep one `PixelSurface` on the model and resize it only when the raster changes. This example draws a circular marker centered in the visible pane.

```go
func drawMarker(s *tidal.Surface, p *tidal.PixelSurface, area tidal.Rect) error {
    m, ok, err := s.MeasureImage(area)
    if err != nil || !ok { return err }
    if w, h := p.Size(); w != m.RasterWidth || h != m.RasterHeight {
        if err := p.Resize(m.RasterWidth, m.RasterHeight); err != nil { return err }
    }
    if err := p.Clear(0x0e152d); err != nil { return err }
    x, y := float32(m.RasterWidth)/2, float32(m.RasterHeight)/2
    if err := p.Circle(x, y, 4, 0xffefbf, 255); err != nil { return err }
    return p.DrawTo(s, area, tidal.ImageOptions{Fit: tidal.ImageStretch})
}
```

The [tide chart](cmd/pixels/main.go) measures just the space between its cell labels. It scales the curves and marker to the pane and keeps standalone PNG and Kitty exports at 640×240.

For pointer input, keep a `tidal.PaneMap{Area: visible, Width: m.RasterWidth,
Height: m.RasterHeight}` for the last drawn frame. Use the clipped cell
rectangle and the raster size you actually stretched over it. In
`MouseEvent`, `x, y, hit := pane.Pointer(e, p)` gives local pixel coordinates.
Without a pixel sample, `pane.Pointer(e)` uses the center of the cell.
During a captured drag, `pane.PointerMode(e, tidal.MapClamp, p)` stays inside
the raster. For a zoomed image, pass the result to `view.PixelAt(x, y)`
to identify a source pixel.

### Enable the optional RGB renderer

Add the `tidal_pixels` build tag to use [PixelSurface](pixels.go). From the full SDK or checkout’s `bindings/go` directory, try the [simulated tide chart](cmd/pixels/main.go). The first two commands work without a terminal.

Upgrade the Go binding, `tidal_pixels.h` and the native pixel library together.
With `tidal_pixels` enabled, cgo links the viewport, gradient and shortcut bar functions
even when your app only uses earlier drawing APIs.

`go doc` can omit declarations behind build tags, including `NewGradient`
and `Arc`. To find the exact sources your app uses, run
`go list -tags tidal_pixels -f '{{.Dir}}' github.com/Aero123421/tidal-kit/bindings/go/v2`
in your module. Open [pixels.go](pixels.go) for paints and surfaces or
[paths.go](paths.go) for vector shapes. This also locates vendored copies.

```sh
go run -tags tidal_static,tidal_pixels ./cmd/pixels --snapshot
go run -tags tidal_static,tidal_pixels ./cmd/pixels --png tide.png
go run -tags tidal_static,tidal_pixels ./cmd/pixels
go test -tags tidal_static,tidal_pixels ./...
```

The snapshot is plain text. The PNG command creates a new file and refuses to overwrite an existing one. In the interactive app, use ← and → to change the selected hour and Esc to quit.

- The interactive chart defaults to `--images=auto`. Use `--images=cells` for a portable color preview or `--mono` for a luminance plot. On a compatible terminal, try `--images=kitty` or `--images=sixel`.
- If the terminal supports SIXEL and you know its cells are 12×24 pixels, use `--images=sixel:12x24`. The chart’s bottom axis leaves room for SIXEL. When the axis disappears on a small screen, the chart extends to the bottom and falls back to cells in SIXEL mode.
- For a single image at the cursor outside the app loop, use `--kitty` on a compatible terminal with space for 80 columns and 16 rows.

For a standalone or generated Go dependency, use `go build -tags tidal_pixels ./...` in your app. It already links statically. For shared builds in a checkout, run `zig build native pixels -Doptimize=ReleaseSafe` at the root and make both shared libraries available at runtime. Use `-tags tidal_pixels` without `tidal_static`.

Create one image and reuse it across frames. This helper loads a static PNG, flattens transparency against a dark background and draws the image into ordinary cells without copying the RGB data into Go memory.

```go
func preview(s *tidal.Surface, data []byte) error {
    p, err := tidal.NewPixelSurface(1, 1)
    if err != nil {
        return err
    }
    defer p.Close()
    if err := p.LoadPNG(data, tidal.PNGOptions{Background: 0x101321}); err != nil {
        return err
    }
    return p.DrawTo(s, s.Area(), tidal.ImageOptions{Background: 0x101321})
}
```

For repeated draws, keep `p` on your model, load only when the source changes, then close it when the app exits. Copies share one lifetime. A failed load or resize leaves the previous image intact. PNG input supports non-interlaced 8-bit images up to 16 MiB, 8192 × 8192 and 16,777,216 total source pixels. Set `AllowTall` for sources up to 32,768 rows. The decoder fits within `MaxWidth` and `MaxHeight` (default 1280 × 960) without enlarging. Use `errors.Is(err, tidal.PNGTooLarge)` to distinguish a size rejection.

- **Drawing.** Pixel surfaces hold up to 8,388,608 pixels with axes of 1–8192. Use `PixelRect` for geometry, `Color` for 0xRRGGBB and alpha 0–255. `PixelSurface.Metrics` and `Text` share the same advance. For host-shaped text, pass an 8-bit coverage bitmap to `Mask`.
- **Clipping.** Call `p.Clip(area, func() error { return p.Clear(0x101321) })`. Coordinates stay absolute. Clips intersect, nest up to 32 levels and unwind even on error or panic. Use one goroutine for the full callback. Finish clipping before resizing or loading a PNG.
- **Transfer.** `RGB` returns an independent copy. `CopyRGB` reuses a caller buffer. `WriteRGB` replaces all pixels, bypassing the clip. `Composite` scales a packed RGB source into a rectangle.
- **PNG export.** `p.EncodePNG()` returns a Go-owned copy of the whole image as a lossless RGB8 PNG, even inside a clip. Keep the bytes after resizing or closing the surface. Large exports can exceed the decoder's 16 MiB input limit. See the [tide chart](cmd/pixels/main.go) for saving a new file.
- **Kitty graphics.** `p.Kitty(id, cols, rows)` and `p.RemoveKitty(id)` return Go-owned command bytes without writing to a terminal. Reserve a unique nonzero image ID. Only send the bytes to a terminal known to support the protocol. Use `DrawTo` for app-managed graphics and cell fallback.

### Draw shortcuts in pixels

**New in 2.1.0.** For a live terminal with `tidal_pixels`, create a dedicated scratch image
once with `tidal.NewPixelSurface(1, 1)`. Check the error, keep the image on
your model, and close it when the app exits. Enable [embedded images](#mix-high-resolution-images-and-cell-widgets)
by returning `tidal.ImagesAuto` from your app’s `ImageProtocol()` method. On each
draw, use the same layout and click handling as a cell bar.

```go
func shortcutsWithPixels(p *tidal.PixelSurface, s *tidal.Surface, area tidal.Rect) (tidal.HintBarLayout, error) {
    items := []tidal.Hint{{Key: "F1", Label: "Help"}, {Key: "Esc", Label: "Close"}}
    return p.PresentHintBar(s, area, items, tidal.HintBarOptions{
        Variant: tidal.HintKeycaps, Wrap: true,
    })
}
```

Pass a `Canvas` instead of `s` for local coordinates. The method draws real
text first, then resizes and paints the scratch image when the terminal can
show an overlay. Missing glyphs, clipping on the scratch image, monochrome
and headless output keep the cell bar. Snapshots retain the text.

For an image or PNG, call `bar, err := p.HintBar(area, 10, 24, items, opts)`
with an integer `tidal.Rect` in absolute pixels. A missing glyph or type
that cannot fit returns `nil, nil` and leaves the image intact. A successful
layout with no visible shortcuts still returns a non-nil bar. Use
`bar.Hit(x, y)` with absolute pixels on the image or `bar.Cells.Hit(col, row)`
with local cells. The pixel method respects the active clip.
`bar.Rect(bar.Cells.Slots[i].Bounds)` gives the full target before clipping.

### Measure localized pixel labels

With `-tags tidal_pixels`, this example centers a label by its ink bounds
and aligns its baseline at y=22. Run once without an argument, then pass
a matching `labels.tka` as the first argument. For a font containing 海
and 月, `Missing` drops from two to zero and `Fallback` becomes two.

```go
package main

import (
    "fmt"
    "math"
    "os"
    tidal "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func main() {
    p, err := tidal.NewPixelSurface(128, 32)
    if err != nil { panic(err) }
    defer p.Close()
    if len(os.Args) > 1 {
        data, err := os.ReadFile(os.Args[1])
        if err != nil { panic(err) }
        if err := p.SetAtlas(data); err != nil { panic(err) }
    }
    const label = "海月 42"
    font := tidal.PixelFont{Size: 16}
    m, err := p.Metrics(label, font)
    if err != nil { panic(err) }
    x := float32(math.Round(float64(128-m.Left-m.Right) / 2))
    advance, err := p.Text(x, 22-m.Baseline, label, font, 0xffffff, 255)
    if err != nil { panic(err) }
    data, err := p.EncodePNG()
    if err != nil { panic(err) }
    fmt.Printf("advance=%.2f fallback=%d missing=%d PNG bytes=%d\n",
        advance, m.Fallback, m.Missing, len(data))
}
```

To generate the file from a font you can redistribute, run
`python3 src/fonts/coverage.py --font /path/to/font.otf --size 16 --chars "海月" --out labels.tka`
in the source checkout. Only generation needs Pillow. Include any required font notices.

`SetAtlas` copies up to 16 MiB. The masks apply at exact sizes for both
weights and survive resizing and PNG loads. A failed replacement keeps the
previous atlas. Redraw after `SetAtlas` or `ClearAtlas`. `PixelFont.Measure`
uses only the built-in font. `Metrics` includes the atlas and accepts up to
4,096 UTF-8 bytes. Its bounds can extend beyond the advance and are all
zero for text without ink.

### Paint a color scale

Use `NewGradient` for linear, radial or clockwise sweep gradients. With
`-tags tidal_pixels`, this example draws a rounded scale and prints the
color at its center. Set each stop’s alpha to 255 for opaque colors.

```go
package main

import (
    "fmt"
    tidal "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func main() {
    p, err := tidal.NewPixelSurface(241, 24)
    if err != nil { panic(err) }
    defer p.Close()
    g, err := tidal.NewGradient(tidal.GradientLinear, tidal.GradientPad,
        0.5, 0, 240.5, 0, []tidal.GradientStop{
            {Offset: 0, Color: 0x173c65, Alpha: 255},
            {Offset: 0.5, Color: 0x70f4ce, Alpha: 255},
            {Offset: 1, Color: 0xffdb95, Alpha: 255},
        })
    if err != nil { panic(err) }
    if err := p.PaintRect(tidal.PixelRect{Width: 241, Height: 24}, 8, g, 255); err != nil {
        panic(err)
    }
    color, err := p.ColorAt(120, 12)
    if err != nil { panic(err) }
    fmt.Printf("#%06x\n", color)
}
```

Use 2–16 stops in order. Equal offsets create a sharp edge. Reuse `g`
with `FillGradient` and `StrokeGradient` to keep the scale aligned across
transformed paths. `g.Sample(120.5, 12.5)` gives the paint color and alpha
at the same pixel center before coverage and overall opacity.

### Draw a signal and mark a sample

`PixelSurface.Trace` strokes up to 1,048,576 regularly spaced samples over
existing pixels. Pass a finite extent with `Min <= Max`. Equal bounds center
the line. NaN and infinities leave gaps. The default stroke is opaque black
and 1.75 pixels wide. This example uses the cyan of the cell trace.

```go
func markSample(p *tidal.PixelSurface, values []float32, i int) error {
    w, h := p.Size()
    plot, err := p.Trace(tidal.Rect{Width: w, Height: h}, values,
        tidal.TraceExtent{Min: -1, Max: 1}, tidal.PixelTraceOptions{Color: 0x69e1e5})
    if err != nil { return err }
    if i >= 0 && i < len(values) {
        if x, y, ok := plot.Point(i, values[i]); ok {
            return p.Circle(x, y, 3, 0xffda78, 255)
        }
    }
    return nil
}
```

The rectangle uses integer pixels. `Point` returns absolute pixel centers
before clipping, so a marker stays aligned when only part of the plot is
visible. To pair the raster with an existing `Surface.Trace`, use its
`Extent` when `HasExtent` is true and set `PixelTraceOptions.Columns` to
its `Area.Width`. Allow at least two pixels per cell column for dot alignment.

### Plot irregular measurements

For a frequency sweep, each reading has its own frequency. Use a logarithmic
axis for 20 Hz to 20 kHz and a descending display range so louder readings
appear higher. [Scale](scale.go) works without a surface or build tags.
This scatter plot uses `tidal_pixels` for the markers and imports `math`.

```go
func sweep(p *tidal.PixelSurface, hz, db []float64) error {
    if len(hz) != len(db) { return tidal.ErrRange }
    w, h := p.Size()
    if w < 2 || h < 2 { return nil }
    x, err := tidal.NewScale(tidal.ScaleLog, 20, 20000, 0.5, float64(w)-0.5)
    if err != nil { return err }
    y, err := tidal.NewScale(tidal.ScaleLinear, -90, 0, float64(h)-0.5, 0.5)
    if err != nil { return err }
    xs, err := x.ProjectAll(hz)
    if err != nil { return err }
    ys, err := y.ProjectAll(db)
    if err != nil { return err }
    for i := range xs {
        if math.IsNaN(xs[i]) || math.IsNaN(ys[i]) { continue }
        if err := p.Circle(float32(xs[i]), float32(ys[i]), 2, 0x69e1e5, 255); err != nil {
            return err
        }
    }
    return nil
}
```

Batch calls preserve indices, marking nonfinite or out-of-bounds samples
with NaN. For live data, reuse slices with `x.ProjectInto(hz, xs)` or map
in place with `x.ProjectInto(xs, xs)`. Each call handles up to 1,048,576
samples. Use `ticks, err := x.Ticks(6)` and `px, ok := x.Project(tick)` for
axis labels. For a pointer at pixel index `i`, recover its frequency with
`freq, ok := x.Invert(float64(i) + 0.5)`.

### Draw a dense series without joining gaps

For sorted, finite frequencies, use `x.Points(y, hz, db)` with the scales
above. Each rounded x column keeps up to four original samples, including
its extremes, in input order. A missing or out-of-range reading starts a
gap. Some short runs within a column can disappear.

```go
points, err := x.Points(y, hz, db)
if err != nil { return err }
for i, point := range points {
    if point.Move { continue } // First sample or a new stroke.
    prev := points[i-1]
    if err := p.Line(float32(prev.X), float32(prev.Y), float32(point.X),
        float32(point.Y), 1.5, 0x69e1e5, 255); err != nil { return err }
}
```

For a live plot, keep a `tidal.SeriesBuffer` and use
`x.PointsInto(y, hz, db, &buf)`. Its output lasts until the next use of
`buf`. The original index is `point.Index`. For a pointer at raster x
position `px`, `i, ok, err := x.Nearest(hz, px)` checks all x values,
including rows with missing y. Ties favor the earliest row.

For a regular trace, `brush.SetDirectional(first, end, reverse)` restores
a half-open sample range after moving a data window. Pass `true` when the
active end is the first sample, so Shift+Arrow keeps moving that end.

### Zoom and pan an image

Keep a source `PixelSurface` and a separate destination for the preview.
Use `sw, sh := src.Size()`, then create
`view, err := tidal.NewImageViewport(sw, sh, 320, 180)` once. Check the
error and keep the [ImageViewport](viewport.go) value on your model.
It holds only geometry, so you can copy it for an independent view.

This example paints the preview at (8, 6) in the destination. On a click
it zooms toward the clicked pixel. Mouse coordinates here are **destination
pixel indices**. Subtract the drawing origin and add half a pixel to pick
the center. A click in the margins leaves the view unchanged.

```go
func zoomPreview(dst, src *tidal.PixelSurface, view *tidal.ImageViewport, x, y int) error {
    px, py := float64(x-8)+0.5, float64(y-6)+0.5
    _, _, hit, err := view.PixelAt(px, py)
    if err != nil { return err }
    if hit {
        if err := view.ZoomAt(view.Zoom()*2, px, py); err != nil { return err }
    }
    return dst.DrawView(src, *view, 8, 6, tidal.SampleAuto, 255)
}
```

`DrawView` respects the destination clip and preserves the margins. Clear
the preview area before repainting when the margins can change. `SampleAuto`
averages source pixels when shrinking and keeps sharp edges when enlarging.
Use `SampleNearest` to inspect individual pixels or `SampleLinear` for
bilinear interpolation.

Pass drag distances in display pixels to `view.Drag(dx, dy)`. Use
`view.Resize(width, height)` when the preview changes size. It keeps zoom
and center within the new pan limits. `view.Reset()` fits the whole image
again. For annotations, `Project` maps a source position to preview pixels
and `Unproject` maps back. Neither clips points outside the image.

### Draw and hit-test a vector path

With `tidal_pixels`, compile the outline once, keep the [VectorPath](paths.go)
on the model and defer `pin.Close()` after successful creation. This marker
has its tip at the origin. Its transform puts the tip at pixel (28, 46).

```go
func makePin() (*tidal.VectorPath, error) {
    return tidal.NewVectorPath([]tidal.PathCommand{
        tidal.MoveTo(0, 0),
        tidal.QuadraticTo(-8, -8, -8, -12),
        tidal.CubicTo(-8, -23, 8, -23, 8, -12),
        tidal.QuadraticTo(8, -8, 0, 0),
        tidal.ClosePath(),
    }, 0.1)
}

func paintPin(s *tidal.PixelSurface, pin *tidal.VectorPath, m tidal.Transform) error {
    if err := s.FillPath(pin, m, tidal.EvenOdd, 0x64ced3, 220); err != nil {
        return err
    }
    return s.StrokePath(pin, m, 1.5, 0xffdf97, 255)
}
```

Pass `m := tidal.Transform{}.Scale(2, 2).Translate(28, 46)` to `paintPin`.
On a click, use the same transform with `hit, err := pin.Contains(m, tidal.EvenOdd, x, y)`
or `pin.ContainsStroke(m, 1.5, x, y)`. Use image pixel coordinates. These
queries ignore opacity and clips. Stroke width stays in device pixels.
Transforms apply in call order. `Rotate` takes radians clockwise.

Start a contour with `MoveTo` or `Arc`, including after `ClosePath()`.
With `math` imported, `tidal.Arc(20, 12, 10, 6, 0, math.Pi/2)` traces
a quarter ellipse clockwise from (30, 12) to (20, 18). Supply positive
radii and a signed sweep of at most one turn in radians. An open contour
connects to the arc’s first point. A zero sweep stops there. A pixel
library that predates this command can return `ErrRange` for a valid arc.

Use `LineTo` for straight segments. Fill implicitly closes open contours.
`EvenOdd` cuts out nested holes regardless of direction. `NonZero` uses
winding direction. Paths accept 1–1,024 commands and up to 1,024 flattened
vertices. Tolerance zero selects 0.2 path units. A smaller value preserves
detail when enlarging and can use more vertices.

### Snap a pointer to an outline

Use `Bounds` to skip distant paths, then `Nearest` to find the closest
point on the transformed centerline. This example allows four pixels on
either side of the outline, so the bounding stroke is eight pixels wide.

```go
func snap(pin *tidal.VectorPath, m tidal.Transform, x, y float32) (tidal.PathNearest, bool, error) {
    box, ok, err := pin.Bounds(m, 8)
    if err != nil || !ok || !box.Contains(float64(x), float64(y)) {
        return tidal.PathNearest{}, false, err
    }
    hit, ok, err := pin.Nearest(m, x, y)
    return hit, ok && hit.Distance <= 4, err
}
```

Draw the snap marker at `hit.X, hit.Y`. The zero-based `hit.Segment` counts
flattened segments across contours, including explicit closes. The first
segment wins ties. `hit.T` is the fraction along it. Use `Bounds(m, 0)` for
the unpadded box. Both queries return `ok == false` for a moves-only path.

To edit in path coordinates, call `inv, err := m.Inverse()` and check for
`tidal.ErrRange` before using it. A singular or out-of-range transform
cannot be inverted. Map the pointer with `px, py, err := inv.Point(x, y)`.
For drag deltas use `vx, vy, err := inv.Vector(dx, dy)` to omit translation.

## Draw a clickable bar chart

Use `plot, err := s.DivergingBars(area, bars, tidal.BarOptions{})` with a slice of `tidal.Bar` values. Each bar has unsigned `Up` and `Down` magnitudes and a `Muted` flag. For example, use `tidal.Bar{Up: 24, Down: 7}` for 24 additions and seven deletions. Set `Selected: &i` to highlight a zero-based source index. Use `Logarithmic: true` for large differences in scale or `Monochrome: true` to choose glyphs that indicate direction without color. A monochrome renderer selects these glyphs automatically and suppresses color escapes. Use `tidal.DuskTheme()` for widgets beside the chart.

Check the error and keep the plot until the next draw. On a mouse press, use `first, end, ok := plot.At(event.X, event.Y)`. When `ok` is true, `bars[first:end]` contains the clicked items. Narrow charts group neighboring bars. Use `rect, ok := plot.Band(i)` to position a tooltip for item `i`.

## Choose a command and review a patch

In a function that takes a unified diff string named `patch` and returns an error, keep the palette and diff view on your UI goroutine. Each constructor copies the input into the native runtime. Use the matching SDK and defer `Close` on each handle. Closing a copy closes every alias.

```go
commands := []tidal.PaletteCommand{
    {Title: "Review patch", Aliases: []string{"diff", "changes"}, Shortcut: "F4"},
    {Title: "Publish", DisabledReason: "Sign in first"},
}
palette, err := tidal.NewCommandPalette(commands)
if err != nil {
    return err
}
defer palette.Close()

view, err := tidal.NewDiffView(patch)
if err != nil {
    return err
}
defer view.Close()
if err := view.SetSplit(true); err != nil {
    return err
}
```

Route events to the active component, including paste boundaries and bytes. Use `result, err := palette.Handle(event)` or `changed, err := view.Handle(event)`. Check the error before using either result. In `Draw`, call `palette.Draw(s, s.Area(), tidal.DefaultTheme())` or the equivalent on `view`.

If a resize or dialog changes focus after a control receives `PasteBegin`, the focus router consumes the remaining bytes. For a retained `Field` or `TextArea`, call `CancelPaste()`. For a retained picker or palette, send focus loss followed by `PasteEnd` directly to the original control. This discards the buffered prefix even when that control is offscreen.

- **Palette.** Dispatch only when `result.Kind == tidal.CommandChosen`. For example, index 0 above opens the review. Both `CommandChosen` and `CommandDisabled` carry the original zero-based `result.Index`. `Selected` gives a preview. A rejected paste blocks Enter until the user edits, moves or resets. Shortcuts are labels and the host binds the keys. See [the palette API](palette.go) and the full SDK’s `bindings/go/palette_test.go`.
- **Diff.** Redraw when `view.Handle` reports a change. Use ↑/↓ to move, n/p to jump between hunks, ←/→ to pan and 0 to reset the horizontal offset. Split mode needs 72 visible columns. Check `info, err := view.Info()` after drawing for the active layout, counts and offset in cells. Check `HasSelection` and `HasHunk` before using the zero-based unified row and hunk indices. See [the diff API](diff.go) and the full SDK’s `bindings/go/diff_test.go`.
- **Dusk and mouse input.** Use `view.DrawDusk(s, area)` for syntax colors, inline changes and a clickable hunk overview. After either draw method, pass absolute, zero-based grid coordinates from a mouse press to `hit, err := view.SelectAt(event.X, event.Y)`. Handle errors and redraw on a hit. Clicking the right side of a paired change selects the addition.

Call `found, err := view.Find("CAFÉ", false)` to highlight the next matching context, removed or added line. Pass `true` to search backwards. Search uses Unicode simple case folding and wraps once. After checking `err`, redraw even on a miss because it clears the highlight. Use `view.ClearMatch()` to remove the highlight without moving. To restore a saved zero-based unified row, call `ok, err := view.SelectRow(row)`. An invalid row returns `false, nil` and leaves the view unchanged.

A palette accepts up to 8,192 commands and 65,536 aliases in 1 MiB including separators. Use UTF-8 without control characters and nonempty titles and aliases. Queries fit 1,024 bytes. The read-only viewer accepts UTF-8 unified patches up to 8 MiB, 100,000 indexed rows and 10,000 hunks. `NewDiffView` returns `tidal.ErrRange` if the native parser rejects the patch or cannot allocate it.

### Attach a comment to a diff row

**New in 2.1.0.** Use this package and its matching header and library. The v2.0.0 download lacks `Row`. Use the unified row index even after clicking a paired change. Skip hunk headers and missing-newline notes, which have no source line.

```go
func commentTarget(view *tidal.DiffView) (tidal.DiffRow, bool, error) {
    info, err := view.Info()
    if err != nil || !info.HasSelection {
        return tidal.DiffRow{}, false, err
    }
    row, ok, err := view.Row(info.Selected)
    return row, ok && (row.OldLine != 0 || row.NewLine != 0), err
}
```

Store `row.Index` with the patch to reopen the comment via `SelectRow`. Both `Index` and `Hunk` are zero-based. Use `NewLine` for additions or context and `OldLine` for deletions. Line numbers start at one, with zero for an absent side. Outside the patch, `Row` returns `ok=false` and a nil error. The strings survive `Close`. Treat `Path` as a patch label only. Both `Path` and `Text` can contain NUL or control characters, so escape them before writing directly to a terminal.

## Run a worker without polling

The full SDK’s `bindings/go/cmd/worker` example reads a regular file on a worker
goroutine. It shows progress in one inline row on Linux and macOS or on
the full screen on Windows. It prints the SHA-256
digest to stdout after terminal restoration. From `bindings/go`, try it with
the module file or substitute a larger file to watch the byte count advance.

```sh
go run -tags tidal_static ./cmd/worker --snapshot
go run -tags tidal_static ./cmd/worker < go.mod
```

On Windows, use `cmd.exe` for file redirection. From PowerShell in `bindings/go` run these commands.

```powershell
go build -tags tidal_static -o worker.exe ./cmd/worker
cmd.exe /d /c ".\worker.exe < go.mod"
```

The snapshot shows the initial row without a terminal. In interactive mode,
press Enter to begin. Use Ctrl+C for prompt cancellation. Esc also cancels,
but on Linux and macOS the input parser uses a 35 ms timeout to tell
a lone Esc from the start of a key sequence. If the app receives the
completed hash during that wait, it prints the digest. If the app handles
cancellation first, it prints no digest.

The worker checks for cancellation between reads. The example requires
a regular file because cancelling a context cannot interrupt an arbitrary
blocked read.

### Deliver work to the UI

Keep the model on the goroutine that calls `Run` or `RunContext`. It runs
`Event`, `Draw`, `Tick` and `Wake` serially. Never give a worker the borrowed
`Surface`. The example uses a buffered channel for reports and a second
channel for notifications.

1. Set `Options.Wake` to a channel created with `make(chan struct{}, 1)`.
   Send the data to a synchronized queue first. Signal afterward with
   `select { case wake <- struct{}{}: default: }`. Pending signals can
   coalesce, so use a separate queue or synchronized state for data.
2. Implement `Wake() tidal.Action` on the model. Drain ready data without
   blocking, update the model and return `Redraw`, `Ignore` or `Quit`.
   The example has room for one report. It skips intermediate progress
   when full and waits for space or cancellation to deliver the final result.
3. Use `tidal.RunContext(ctx, model, options)` for external cancellation.
   The example obtains its context with `signal.NotifyContext`. Cancel
   and join your workers on every exit, including terminal setup failure.
   Report errors after returning from the loop so the terminal is restored.

A wake interrupts a terminal wait even while focus is elsewhere. Periodic
`Tick` callbacks pause on focus loss. Closing the wake channel disables
further notifications without quitting the app. A cancellable context and
a wake channel share one helper goroutine. Plain `Run` without a wake
channel creates none.

`RunContext` returns an error matching `ctx.Err()` on cancellation,
including before startup. Cancelling during `Draw` discards that frame.
On Linux and macOS, cancellation can interrupt stalled terminal output
once the session opens. Ordinary worker notifications stay queued for
the UI. Callbacks, file reads and Windows console writes still need to
return on their own.

If the terminal stops accepting output, restoring input settings may
succeed even when the cursor or alternate screen cannot be reset. Check
`errors.Is(err, tidal.ErrTerminalIO)` even when the error also matches
`context.Canceled` or `context.DeadlineExceeded`. Use a matching header
and native library with `tidal_app_request_stop` support. A missing
`Wake` method with a configured channel returns `tidal.ErrRange`.

## Test a resize

From `bindings/go` in the full SDK, run `go test -tags tidal_static ./cmd/projects -run TestReviewPointerAndResize`. Projects checks that resizing a dialog preserves focus and that Enter cannot print when the action no longer fits.

In your own `TestScreen` test, draw once with `screen.Step(0)`, then call `screen.Resize(32, 8)` and step again. Check each error and compare the visible rows from `screen.Snapshot()`. Repeat at the original size to check that the selection returns.

## Test worker updates and inline layouts

In this checkout, an inline test screen ignores mouse reports from `Feed`, `Dispatch` and `DispatchMouse`. The outer terminal can report a click without telling the app where the prompt begins.

**New in 2.1.0.** Use the matching native build. Each `screen.Feed(...)` represents one terminal read. If a bracketed paste opener spans two reads, the paste survives reflow when the same control keeps keyboard focus. If the `FocusRouter` owner changes, the screen drops the paste and an adjacent Enter in the read containing its closing delimiter. With `FocusedInput` enabled, changing window focus via `Dispatch` also cancels a split opener or unfinished paste and suppresses an adjacent Enter or CRLF in that read. Send Enter in a separate call to test a fresh submission.

`TestScreen` drops partial mouse presses and moves across a changed hit map, resize or window focus change sent with `Dispatch`. With a standalone `Parser`, call `RetirePointer()` between `Feed` calls when input targets change. Keys, pasted text and releases of existing drags still arrive. Older ABI 1 libraries ignore action 258.

Each `TestScreen` call to `Feed` represents one terminal read. In full-screen mode, a discarded left press or its late release also drops an immediately following Enter or CRLF in that read. Ctrl+Enter and Enter in a later read still arrive. Inline screens ignore mouse reports and keep the following keys. Use a matching native library for this behavior.

`NewTestScreen` uses physical terminal dimensions. With `InlineRows: 1`, a
60 × 24 terminal gives the model a 60 × 1 grid. Changing only the physical
height still requests a full repaint because the prompt can move. Both
live and test sessions reject mouse reporting in inline mode. The byte
count from `Step` measures the grid diff from `Surface.Render`, excluding
terminal positioning for the inline session.

[TestScreen](testing.go) never consumes `Options.Wake`. Queue a result yourself,
call `action, err := screen.Wake()` and check the error. The manual call works
without a configured channel. If the model has no handler, it returns
`tidal.Ignore` and a nil error. Then call `bytes, drew, err := screen.Step(0)`
to draw any requested changes. With [a redraw limit](#limit-redraws-during-input-bursts),
advance the clock to the next frame instead. See the full SDK’s
`bindings/go/cmd/worker/main_test.go`
for focus loss, read failures and cancellation with a full queue.
