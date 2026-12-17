# Tidal Kit documentation

[Home](../README.md) · [日本語](../README.ja.md) · [What's changed](../CHANGELOG.md) · [Upgrade from 1.x](PORTING.md) · [Contributor guide](../CONTRIBUTING.md)

[Install](INSTALL.md) · [日本語の導入手順](INSTALL.ja.md) · [CLI](CLI-INSTALL.md) · [Browser playground](WEBSITE.md) · [Publication](PUBLISHING.md)

From the current checkout, [choose a starter](NEW-PROJECT.md), [add a local dependency](DISTRIBUTION.md#add-the-framework-to-existing-code) or [package a runnable app](DISTRIBUTION.md). For release engineering, see [native C SDKs](C-INSTALL.md), [portable Rust and Go packages](PORTABLE-DEPS.md), [Python wheels](WHEELS.md) and [download verification](RELEASE-INTEGRITY.md).

Start with a [working app](STARTERS.md), [check your toolchain](DOCTOR.md) or [watch the screen change as you edit](PROJECT-CLI.md). Commands that use `dist/` assume an unpacked [matching SDK ZIP](https://github.com/Aero123421/tidal-kit/releases) or a [local distribution build](../CONTRIBUTING.md#rehearse-a-release). For supported hosts and the checks completed on each, see [validation](VALIDATION.md).

The 2.1.0 SDK includes 26 prebuilt examples. From the extracted `tidal-kit` directory, run `sh demo.sh help` or `.\demo.ps1 help` in Windows PowerShell. Try [Inspect](INSPECT.md) by replacing `help` with `inspect`.

Search this SDK offline with `node tools/help.mjs`. The [manual](MANUAL.md) opens a matching example, follows links and sends a selected section to stdout. [日本語で検索する](MANUAL.ja.md) · [AI 向けの実装ガイド](AI.ja.md)

## Choose your entry point

[Who owns the terminal?](ARCHITECTURE.en.md) Follow a keypress through a real app, or keep your existing event loop and use the renderer on its own. [Compare APIs](API.en.md) to find equivalent calls and working examples in another language.

| Host | What it provides | Begin here |
| --- | --- | --- |
| Zig 0.14.1 | Full source framework, typed layouts, widgets, event loop, raw cell and pixel rendering | [Start a new app](STARTERS.md) · [Use your build](EMBED.md) · [Public module](../src/root.zig) |
| Zig 0.17.1 | Native adapter with an app loop, picker, multiline editor, virtual list and test screen | [Adapter guide and target requirements](../bindings/zig17/README.md) |
| Rust 1.74+ | Native app loop, worker wakeups, focus routing, image panes, headless screens | [Install](INSTALL-NATIVE.md) · [Compose a view](RUST-COMPONENTS.md) · [Examples](../bindings/rust/README.md) |
| Go 1.20+ | Context cancellation, focus routing, image panes, headless screens. Requires cgo. | [Install](INSTALL-NATIVE.md) · [Compose a view](GO-COMPONENTS.md) · [Examples](../bindings/go/README.md) |
| C11 | Callback runner, or your own terminal I/O with opaque handles. ABI 1. | [Write an app](C.md) · [Native loop](../include/tidal_app.h) · [Cells and input](../include/tidal.h) · [Pixels](../include/tidal_pixels.h) |
| JavaScript and TypeScript on Node.js 20+ | Wasm core, composable views, image panes, transcripts and headless screens | [Core](../bindings/js/README.md) · [React](../bindings/react/README.md) · [Solid](../bindings/solid/README.md) |
| Python 3.9+ | Native event loop, asyncio, workers, focus routing, image panes and headless screens | [Python guide](../bindings/python/README.md) · [Async app](../bindings/python/async_dashboard.py) |

The Zig source examples and tests run offline. Rust and Go can use a [standalone archive](INSTALL-NATIVE.md#choose-a-package) for the target or generate a local dependency from the full SDK. The Node package contains its Wasm modules. Framework adapters need their peer dependencies. To help a coding agent work with a local SDK, share the [implementation guide](AI.md) and [skill](../skills/tidal-kit/SKILL.md).

## Build by task

| I want to… | Read | Try or inspect |
| --- | --- | --- |
| Share styles and spacing across seven languages | [Design system](DESIGN.md) · [日本語](DESIGN.ja.md) | [Files](FILES.md) · [Compare layouts and SVG](../tests/workspace_parity.py) |
| Fit translated controls at different widths | [Wrap controls](FLOW.md) · [日本語](FLOW.ja.md) | [Shared geometry](../tests/flow_parity.py) |
| Keep a match visible in a long label | [Fit and highlight](READABLE-LABELS.md) · [日本語](READABLE-LABELS.ja.md) | [Search a spreadsheet](SHEET.md) |
| Give a dialog its own shortcuts | [Active commands](SHORTCUTS.md) · [日本語](SHORTCUTS.ja.md) | [Key and click tests](../tests/shortcuts_parity.py) |
| Show progress without taking over stdin | [Live output](LIVE.md) · [日本語](LIVE.ja.md) | [Transfer meter](../examples/meter.zig) · [Pipeline tests](../tests/meter.py) |
| Build a searchable help viewer | [Manual](MANUAL.md) · [日本語](MANUAL.ja.md) | [Search and navigation](../tools/manual/reader.mjs) · [Clickable spans](../tools/manual/article.mjs) |
| Drag a time range across midnight and pass it to a CLI | [Quiet hours](QUIET-HOURS.md) · [日本語](QUIET-HOURS.ja.md) | [Node.js controller](../examples/quiet-hours/picker.mjs) · [Try the cell display](quiet-hours-cells.png) |
| Measure translated labels and export a PNG | [Label proof](LABELS.md) · [日本語](LABELS.ja.md) | [Python CLI](../bindings/python/proof.py) · [Font atlas generator](../src/fonts/coverage.py) |
| Fill paths or stroke arcs with color ramps | [Gradients and arcs](PAINTS.md) · [日本語](PAINTS.ja.md) | [A 24-hour dial](../examples/quiet-hours/dial.mjs) · [Cross-language pixel tests](../tests/image_parity.py) |
| Compare two screenshots and report changed pixels in CI | [Inspect](INSPECT.md) · [Combine images and cells](PANES.md) | [Image viewport](../examples/inspect_view.zig) · [CLI](../examples/inspect.zig) |
| Plot irregular readings or choose a logarithmic axis | [Scales](SCALES.md) · [日本語](SCALES.ja.md) | [Projection and inverse mapping](../tests/scale_parity.py) |
| Zoom into a CSV and send selected records to a pipe | [Plot](PLOT.md) · [日本語](PLOT.ja.md) | [Real terminal captures](TERMINAL-CAPTURES.md) · [Selection and resize tests](../tests/plot.py) |
| Keep diagrams sharp around a help menu in xterm | [SIXEL image panes](SIXEL-PANES.md) · [日本語](SIXEL.md) | [Terminal capture](TERMINAL-CAPTURES.md#xterm-with-sixel) |
| Pick PNG files from a responsive grid | [Contact sheet and tile layout](TILES.md) · [日本語](TILES.ja.md) | [Browser](../examples/contact.zig) · [Binding tests](../tests/tiles_parity.py) |
| Browse CSV or pipe a rectangle into another command | [Sheet](SHEET.md) · [Virtual data grids](DATA-GRID.md) | [CSV reader](../src/delimited.zig) · [Interactive heatmap](../examples/sheet_paint.zig) |
| Search a long document and follow clickable text after a resize | [Indexed documents](DOCUMENT.md) | [Offline API browser](../examples/reference.mjs) · [Interaction tests](../tests/reference.test.mjs) |
| Find a slow frame and export a selected interval | [Trace and range selection](TRACE.md) | [Timings](../examples/timings.zig) · [Session recorder](../bench/session.mjs) |
| Preview motion and export a CSS easing curve | [Motion](MOTION.md) · [日本語](MOTION.ja.md) | [Bézier editor](../examples/easing.zig) · [Timing functions](../src/bezier.zig) |
| Find a failure across several colored logs | [Logs](LOGS.md) · [Resizable panes](SPLIT.md) | [Worker](../examples/log_source.zig) · [Search](../examples/log_search.zig) |
| Confirm a streamed request and emit a decision | [Approvals](APPROVALS.md) · [日本語](APPROVALS.ja.md) | [Node.js reviewer](../examples/approvals.mjs) |
| Stage selected edits in a working tree | [Git hunk selection](GIT-REVIEW-STAGE.md) · [日本語](GIT-REVIEW-STAGE.ja.md) | [Python reviewer](../examples/git_review_stage.py) |
| Open a menu at a moving button or show a tooltip | [Anchored menus](POPOVERS.md) | [Dialog tests](../src/dialog_test.zig) |
| Select overlapping shapes by their outlines | [Vector drawing and hit testing](VECTOR.md) | [Hit and render checks](../tests/image_parity.py) |
| Separate double-clicks from drags without delaying the first click | [Gestures](GESTURES.md) · [日本語](GESTURES.ja.md) | [Inspect](../examples/inspect_view.zig) · [Timed events in every language](../tests/gesture_parity.py) |
| Follow a changing layout with arrow keys | [Directional focus](NAVIGATION.md) · [日本語](NAVIGATION.ja.md) | [Confirmation dialog](../examples/projects.zig) · [Binding tests](../tests/navigation_parity.py) |
| Add search, details and a confirmation step | [Forms, focus and layouts](COMPONENTS.md) | [Project review](../examples/projects.zig) |
| Review a JSON profile before piping it to another command | [Preferences](PREFERENCES.md) · [日本語](PREFERENCES.ja.md) | [Nested dialogs](DIALOGS.md) · [Editor](../examples/preferences.zig) |
| Keep primary actions visible as a window narrows | [Responsive tracks](ARRANGE.md) · [日本語](ARRANGE.ja.md) | [Settings form](../examples/scroll_form.zig) |
| Keep field labels and check asynchronous replies | [Form rows](FORM-ROWS.md) · [日本語](FORM-ROWS.ja.md) | [Layout tests](../src/form_test.zig) · [Async Python example](../bindings/python/README.md) |
| Highlight a row without overwriting the next column | [Clipped drawing](CANVAS.md) · [日本語](CANVAS.ja.md) | [Dialog in C](../examples/queue.c) · [Compare all bindings](../tests/interaction_parity.py) |
| Move a pointer over a large static image | [Cell layers](LAYERS.md) · [日本語](LAYERS.ja.md) | [Measure replay cost](../bench/layers.zig) |
| Choose a theme and test it on a 256-color terminal | [Palette](PALETTE.md) · [日本語](PALETTE.ja.md) | [Interactive wheel](../examples/palette_wheel.zig) · [Use the export in seven languages](../tests/palette_clients.py) |
| Select files across searches and pipe the original paths | [Choose](CHOOSE.md) · [日本語](CHOOSE.ja.md) · [Terminal I/O](TERMINAL.md) | [NUL-delimited filenames and filters](../examples/choose.zig) |
| Let people discover and run actions | [Command palette](COMMANDS.md) | [Command dashboard](../examples/commands.zig) |
| Fit shortcuts to a changing window | [One-row keyboard hints](HINTS.md) · [日本語](HINTS.ja.md) | [Clickable export](../examples/ease_paint.zig) · [Checked counts](../src/multi_picker.zig) |
| Style and route a shortcut bar | [Spacing, priority and hit areas](HINT_BARS.md) · [日本語](HINT_BARS.ja.md) | [Inspect](../examples/inspect_view.zig) · [Offline playground](../TidalKit.html) |
| Edit a message with undo and paste | [Multiline drafts](TEXTAREA.md) | [Compose](../examples/compose.zig) |
| Browse a large queue or tree | [Virtual lists](JOBS.md) · [Tables, trees and logs](DATA.md) | [Jobs](../examples/jobs.zig) |
| Keep the UI responsive as data arrives | [Streaming](STREAMING.md) · [Wake an idle loop](WORKERS.md) | [Build log](../examples/stream.zig) · [File hash](../examples/worker.zig) |
| Review tracked changes, staged files or a branch | [Git reviewer](GIT-REVIEW.md) | [tidal-review](../examples/review.zig) |
| Plot additions and deletions, then click to drill down | [Diverging bar charts](CHARTS.md) | [File map](../examples/review/map.zig) |
| Sample waves, rotate a knot or inspect Unicode | [Horizon, Orbit and Type](GRAPHICS.md#horizon) | [Terminal demo](../examples/demo.zig) |
| Inspect a patch | [Review or pick a patch line](DIFF.md) · [日本語](DIFF.ja.md) | [Changes](../examples/changes.zig) |
| Review a coding session with screenshots | [Node.js event stream and notes](AGENT-UI.md) | [Local viewer](../TidalSession.html) · [Session example](../examples/session.mjs) |
| Draw an animated panel | [Cells and pixels in Zig](GRAPHICS.md) · [JS and Wasm](../bindings/js/README.md) · [Native pixel API](../include/tidal_pixels.h) | [Terminal demo](../TidalDemo.html) · [Gallery](../TidalKit.html) · [Studio](../TidalStudio.html) |
| Reproduce a bug without a terminal | [Manual time, raw input and snapshots](TEST-SCREEN.md) | [Tour generator](../examples/tour.zig) · [Cross-language tests](../tests/review_parity.py) |
| Share a layout for review | [Save text and SVG in seven languages](SNAPSHOTS.md) | [96-column dial](quiet-hours.svg) · [18-column form](quiet-hours-compact.svg) |

## Ship and maintain

- **Access and input.** [Keyboard navigation and color](ACCESSIBILITY.md), [search across scripts](TEXT-SEARCH.md), [text width and editing boundaries](TEXT-WIDTH.md), [Japanese IME](IME.md).
- **Terminal behavior.** [xterm](XTERM.md), [tmux](TMUX.md), [SSH](SSH.md) and [libvterm](VTERM.md) cover different parts of a terminal session. [ARM64](ARM64.md) documents emulated runs.
- **Visual checks.** [Reproduce terminal screenshots](TERMINAL-CAPTURES.md) and [compare the same layout at multiple sizes](TEST-SCREEN.md).
- **Performance.** [Compare launch time and memory](PERFORMANCE.en.md#compare-two-revisions), [time a keystroke](TYPING.md), [type during image updates](SESSION-PERFORMANCE.md) and [compare JS buffer operations](COMPARISON.md). Each measures a different workload. See [raw reports](../reports) and [design tradeoffs](ECOSYSTEM.md) when evaluating a fit.
- **Releases.** [Compatibility and validation](VALIDATION.md), [security policy](../SECURITY.md), [licensing](../NOTICE), [workflow](../.github/workflows/ci.yml).

## 日本語のガイド

日本語で読める導入手順と、実装の仕組みを詳しく扱う資料です。上の英語のガイドには、同じSDKで試せるアプリとテストが載っています。

- **入力と確認**　[通知設定を JSON で受け渡す](PREFERENCES.ja.md) · [確認画面からヘルプを開く](DIALOGS.ja.md)
- **画面のデザイン**　[7 言語で配色と余白を共有する](DESIGN.ja.md) · [Files の一覧とプレビュー](FILES.ja.md)
- **アプリを動かす**　[画像比較](INSPECT.ja.md) · [CSV の範囲選択と出力](SHEET.ja.md) · [ログ検索](LOGS.ja.md) · [グリッド](DATA-GRID.ja.md) · [セルと画像を組み合わせる](PANES.ja.md)
- **文書を読む**　[長文の検索とリンク](DOCUMENT.ja.md) · [API の閲覧と宣言の出力](../examples/reference.mjs)
- **画面を共有する**　[7 言語での SVG 出力](SNAPSHOTS.ja.md) · [96 列の文字盤](quiet-hours.svg) · [18 列の入力欄](quiet-hours-compact.svg)
- **性能を調べる**　[遅いフレームと範囲選択](TRACE.ja.md) · [計測データ](../examples/session.ms)

- **導入**　[環境を確認する](DOCTOR.ja.md) · [最初のアプリを作る](STARTERS.ja.md) · [採用の進め方](ADOPTION.md) · [Zig](ZIG.md) · [Rust](RUST.md) · [Go](GO.md) · [C11](C.ja.md) · [Python](PYTHON.md) · [Node.js](../bindings/js/README.ja.md) · [React](../bindings/react/README.ja.md) · [Solid](../bindings/solid/README.ja.md)
- **基本設計**　[構成](ARCHITECTURE.md) · [API](API.md) · [フォーカスとモーダル](SCENE.md) · [UIツリー](TREE.md) · [日本語とUnicode](UNICODE.md) · [取り扱い上の注意](SAFETY.md)
- **エディタと作業履歴**　[エディタ](EDITOR.md) · [1行入力](LINE-EDITOR.md) · [履歴](SESSION.md) · [Markdown](MARKDOWN.md) · [装飾と仮想スクロール](RICHTEXT.md) · [画像添付](ATTACHMENTS.md) · [キャプチャ](CAPTURES.md)
- **画像とアニメーション**　[ギャラリー](GALLERY.md) · [セルとピクセル](HYBRID.md) · [Studio](STUDIO.md) · [操作デモ](FILM.md) · [ピクセルAPI](PIXELS.md) · [RGB画像](IMAGES.md) · [ラスタライズ](RASTER.md) · [メニューの配置](POPOVERS.ja.md) · [ベクター](VECTOR.ja.md) · [文字](TYPEFACE.md) · [端末への送信](PRESENTER.md) · [Kitty](KITTY-JS.md) · [SIXEL](SIXEL.md)
- **運用と移行**　[2.0の対象](V2.md) · [移行](MIGRATION.md) · [OS別の対応](PLATFORMS.md) · [互換性](COMPATIBILITY.md) · [ホスト診断](HOST-CHECK.md) · [Windows](WINDOWS-QA.md) · [性能](PERFORMANCE.md) · [ストリーム](STREAM.md) · [検証記録](VERIFICATION.md) · [開発への参加](../CONTRIBUTING.ja.md)
