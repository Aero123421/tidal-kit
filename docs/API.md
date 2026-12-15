# API ガイド

[English](API.en.md) · [言語別の導入](STARTERS.ja.md) · [Zig で始める](ZIG.md) · [全体の設計](ARCHITECTURE.md) · [2.x の互換性方針](V2.md) · [移行](MIGRATION.md)

## どの層から使うか

既存のアプリに組み込むなら、いまデータを扱っている言語から始められます。たとえば [Inspect](INSPECT.ja.md) で使う RGB 画像の表示、表示領域の計算、クリックした位置から元の画素を求める処理は、7 言語に共通しています。

入力、再描画、終了時の端末復元を任せる場合は「アプリの起動」の列を見てください。すでにイベントループがあれば「メモリ上に描画」の API だけでも使えます。[画面テスト](TEST-SCREEN.md)では、端末を開かずにキー操作やサイズ変更を再現できます。

| 言語 | アプリの起動 | メモリ上に描画 | 画面テスト・検査 |
| --- | --- | --- | --- |
| [Zig 0.14.1](ZIG.md) | `ui.run` | `ui.Grid`、`ui.Renderer` | `ui.testing.init` |
| [Rust](RUST.md) | `run` | `Tidal` | `TestScreen` |
| [Go](GO.md) | `Run` | `Surface` | `NewTestScreen` |
| [C11](C.ja.md) | [tidal_app.h](../include/tidal_app.h) の `tidal_run` | `tidal_create` | [`tidal_test_screen`](C.ja.md#カウンターをテストする) |
| [Python](PYTHON.md) | `App.run`、`run_async` | `Tidal` | `TestScreen` |
| [JavaScript・TypeScript](../bindings/js/README.md) | Node.js の `runApp` | `Tidal` | `tidal-kit/testing` の `TestScreen` |

[Zig 0.17.1 アダプター](../bindings/zig17/README.md)は配布用の静的ライブラリを使い、`App.run`、`Canvas`、`TestScreen` などを提供します。[型付きビュー](COMPONENTS.md)を含むソース版のフレームワークには Zig 0.14.1 が必要です。TypeScript は JavaScript と同じ実装に、同梱の型宣言を組み合わせて使います。

このソースでは、Zig、C、Rust、Go、Python、JavaScript、TypeScript から共通の[デザインシステム](DESIGN.ja.md)と一覧・詳細の配置を使えます。[Files](FILES.ja.md) でペイン間のフォーカスと選択を試せます。Zig 0.14.1 には型付きビューの設定機能もあります。いずれも v2.0.0 のリリース後に追加した機能です。

## 別の言語に移すとき

[キーガイドの設計](HINT_BARS.ja.md)に 7 言語の計測と描画の入口をまとめています。端末の文字と画像を使い分ける方法は[実際のクライアント](../tests/bar_terminal)で確認できます。

| 目的 | 各言語で試せること | コードを見比べる |
| --- | --- | --- |
| [候補を選ぶ](CHOOSE.ja.md) | 絞り込みや複数選択の後も元の行番号を保持する | [Picker](../tests/picker_parity.py) |
| [アプリをテストする](TEST-SCREEN.md#split-a-click-across-a-resize) | クリックの途中で端末の大きさを変え、全画面とインラインでどの形式が選ばれるかを確かめる | [テスト画面](../tests/screen_parity.py) |
| [ログを検索する](LOGS.ja.md#検索プレビューを実装する) | 色指定や不可視のタイトルを除いて検索し、端末の列位置を使って強調する | [ANSI](../tests/ansi_parity.py) |
| [差分を読む](DIFF.md#attach-a-comment-to-a-source-line) | 左右の行を選び、パッチ内のファイル名、元の行番号と本文を取得する | [Diff](../tests/diff_parity.py) |
| [本文を編集する](TEXTAREA.md) | 改行を保持し、貼り付けを取り消し、表示幅に合わせて折り返す | [TextArea](../tests/editor_parity.py) |
| [ダイアログを重ねる](DIALOGS.ja.md) | 元の操作先に戻り、画面の切り替えで押したままのボタンを解除する | [ネイティブ版のテスト](../tests/native_focus.c) |
| [画面に収める](ARRANGE.ja.md) | 優先度、最小幅、最大幅、重みで領域を割り当てる | [17 通りの配置](../tests/arrange_parity.py) |
| [部品を折り返す](FLOW.ja.md) | ボタンの実測幅で配置し、同じ領域でクリックを判定する | [折り返し](../tests/flow_parity.py) |
| [ラベルを収める](READABLE-LABELS.ja.md) | 文字のまとまりを保ちながら、パスの一部や検索語の前後を表示する | [先頭と末尾](../tests/fit_parity.py) · [検索結果](../tests/excerpt_parity.py) |
| [状態を 1 行で示す](DESIGN.ja.md) | 右端に現在位置を残し、優先度の低い項目から短縮する | [ステータス行](../tests/workspace_parity.py) |
| [キーを割り当てる](SHORTCUTS.ja.md) | 表示中の画面に合わせてキーの案内を切り替え、未処理の入力やクリックを操作に対応付ける | [ショートカット](../tests/shortcuts_parity.py) |
| [表を移動する](DATA-GRID.md) | 表示中の行を描画し、セルの選択を保ちながらスクロールする | [DataGrid](../tests/grid_parity.py) |
| [ドラッグを追う](GESTURES.ja.md) | 押した位置と移動量を使って操作を判定する | [Gesture](../tests/gesture_parity.py) |
| [グラデーションを描く](PAINTS.ja.md) | 色を補間し、曲線を描き、パスを塗りつぶす | [画素の比較](../tests/image_parity.py) |
| [グラフを調べる](SCALES.ja.md) | 値と座標を変換し、欠損区間を保ち、元の観測点を探す | [Scale と Series](../tests/scale_parity.py) |
| [進捗を表示する](LIVE.ja.md) | ログの下に進捗を表示し、完了時に表示領域を片付ける | [Live](../tests/live_parity.py) |
| [SVG を保存する](SNAPSHOTS.ja.md) | 端末へ送る次の差分を保ったまま画面を書き出す | [SVG](../tests/svg_parity.py) |

編集操作なら [Zig](../tests/editor_parity/main.zig)、[Rust](../tests/editor_parity/main.rs)、[Go](../tests/editor_parity/main.go)、[C](../tests/editor_parity/main.c)、[Python](../tests/editor_parity.py)、[TypeScript](../tests/editor_parity/main.mts) の比較用プログラムに同じ入力例が載っています。同じファイルを JavaScript として直接実行し、TypeScript としてコンパイルしたコードと出力を照合します。

- **パイプ**　POSIX では制御端末を使うと、標準入力からデータを読みながらキーで候補を選べます。[Node.js の CLI](../bindings/js/README.md#add-a-prompt-to-a-typescript-cli) で `terminal: "stderr"` を使うときは、標準入力をキー入力用に空け、選択肢を引数などから渡します。
- **画像**　手元の RGB データは[画像ペイン](PANES.md)で文字と一緒に表示できます。画像を生成するには Zig の `raster.Surface`、[C の画素 API](../include/tidal_pixels.h)、各言語の `PixelSurface` を使います。Rust は `pixels` フィーチャー、Go は `tidal_pixels` ビルドタグを有効にします。
- **位置**　端末の列、元画像の画素、UTF-8 のバイト位置を区別します。端末のサイズが変わったら、実際に画像が収まる矩形を取り直してから入力位置を変換します。[文字幅の扱い](TEXT-WIDTH.md)も参照してください。

Linux x86-64 では、[開発環境](../CONTRIBUTING.ja.md)を用意して次のコマンドで確認できます。`tsc` の場所は環境変数 `TSC` でも指定できます。

```sh
zig build native native-static pixels wasm -Doptimize=ReleaseSafe
python3 -I tests/cross_language.py --list
python3 -I tests/cross_language.py --only editor --link shared
```

`--only` と `--link` を省くと全分野を共有・静的リンクの両方で検査します。Python は常に共有ライブラリを、JavaScript と TypeScript は Wasm を使います。

## 描画の基本

```zig
var r = try ui.Renderer.init(allocator, 80, 24);
defer r.deinit();
const c = r.canvas();
c.clear(.{ .bg = 0x0b0e18 });
const parts = ui.layout.split(c, .horizontal, 1, &.{
    .{ .fixed = 24 }, .{ .flex = 1 },
});
const sidebar = ui.widgets.panel(parts[0], "Files", .{});
var selection = ui.widgets.Selection{};
ui.widgets.list(sidebar, &.{ "main.zig", "README.md" }, &selection, .{});
const body = ui.widgets.panel(parts[1], "Preview", .{});
_ = body.text(1, 1, "こんにちは", .{ .fg = 0x69e1e5, .bg = 0x0b0e18 });
_ = try r.present(writer);
```

座標の原点は左上の (0, 0) です。Canvas は借用した軽量な値です。view は親の範囲に収まるよう切り取り、子の座標を 0 から始めます。所有する Grid や Renderer の移動、リサイズ、解放をまたいで保持しないでください。セル配列は直接編集せず、描画メソッドを使ってください。

画面は前フレームを保持します。静的な画面なら変更した領域だけ塗り直します。文字を短くすると末尾が残るので、可変長のラベルは行をクリアしてから描きます。毎フレーム全体を clear して描いても出力は差分になります。別の出力で端末が書き換わった場合は invalidate を呼びます。

- Canvas は bounds、view、clear、fill、put、get、text、print を持ちます。text と print は消費した列数を返します。複数行には widgets.paragraph が使えます。
- Style の fg と bg は 0xRRGGBB。attrs は bold、dim、italic、underline、reverse、strike。色以外の装飾は端末により対応が異なります。
- layout.split は余白、固定幅、百分率、残りの重み付き配分の順に割り当てます。splitInto は呼び出し側が結果の配列を用意する実行時版です。center で中央に置き、local でマウスの絶対座標を判定・変換できます。
- widgets は panel、label、paragraph、tabs、button、list、table、scrollbar、field、spinner、progress、sparkline を提供します。Selection と Editor はフレームをまたいでモデル側で保持します。操作と描画は独立しているのでボタンへのイベント配信はアプリが行います。
- Editor.init に呼び出し側のバッファを渡します。handle はキー処理、insert は一括挿入です。容量、UTF-8、制御文字を検査し、挿入全体の成否を返します。文字数の上限をユーザーに知らせる必要があるときは insert の結果を使ってください。

## 動きと図形

```zig
const pix = ui.graphics.Pixels.braille(body);
pix.line(0, 0, pix.width() - 1, pix.height() - 1, 0x6ae0de);
pix.circle(18, 14, 10, 0xfe9180);
```

点字は 1 セルを横 2 × 縦 4 に分け、最後に描いた色を 8 点で共有します。Pixels.half は 1 × 2 で上下に異なる色を使えます。どちらも同じ文字セルに描くため既存の文字を置き換えます。plot、line、bezier、circle、disc、rect、fillRect は符号付き座標を受け付けます。gradient は背景、ramp は多色補間です。

motion.Tween は秒を受け取る補間です。once、loop、ping_pong が使え、途中で retarget しても値が飛びません。motion.Spring は target を変更し、advance に前回からの経過秒数を渡します。止まったら moving が false になります。アニメーションを省く場合は Tween の duration を 0 にするか Spring.snap を呼びます。

## イベント駆動のアプリ

ui.run の model は event と draw を公開します。event の戻り値は ignore、redraw、quit です。Ctrl+C は既定でループが処理します。モデル側が受け取る場合は quit_on_ctrl_c を false にします。fps は既定 0 で、自動アニメーションを行いません。周期更新には tickIntervalMs と onTick を実装します。入力に伴う描画は `max_redraw_fps` でまとめられます。Node では `maxRedrawFps` を指定します。fps を指定しても animating() が false なら連続描画を止められます。Frame.last に前回の bytes、compared、glyphs、moves が入ります。

input.Event は key、mouse、focus、paste_begin、paste_byte、paste_end に分かれます。interaction.Focus は Tab と Shift+Tab の循環、interaction.Paste はバッファの上限を超えた貼り付け全体の拒否に利用できます。貼り付けが大きくてもメモリは固定です。独自ループで Parser.feed を呼んだ後は drain が null を返すまで読み出し、未完の Escape は短い無入力時間を置いて timeout で確定します。

## 複数の部品を組み合わせる

- [ui.view.UI](COMPONENTS.md) は enum で操作対象を識別し、コントロールに入力を渡します。入力欄や選択状態はモデルに残します。ダイアログを閉じたときは直前に操作していた部品にフォーカスが戻ります。データの置き換えで操作対象が変わるときは `screen.invalidate()` で古い操作領域を破棄します。
- [Table・Tree・LogView](DATA.md) と [Diff](DIFF.md) は表示中の行を描きます。ポインター入力、並べ替え、検索で必要な情報と計算量は各ガイドに記載しています。

- `layout.gridViews` は列と行の Track をそれぞれ指定します。`layout.Wrap.next` は要求した矩形を横に並べ、収まらなければ次の行へ移ります。
- [Scene](SCENE.md) を使うと、小さな部品ごとにIDを登録し、Tab移動、マウスキャプチャ、親へのイベント伝播、モーダル内のフォーカス管理をまとめられます。
- [richtext と virtual](RICHTEXT.md) はストリームの断片、Markdown、構文強調、表示範囲だけを作るリスト、上限付きのログに対応します。
- [editor.Editor](EDITOR.md) が複数行、widgets.Editor が単行の入力を担当します。[image.Image](IMAGES.md) は RGB の画素配列を受け取ります。

## 画面を取得する

`ui.snapshot.write(&grid, writer)` と `ui.snapshot.length(&grid)` は差分を確定せず、行末の空白を残し、行と行の間だけに LF を入れます。幅 2 の文字は 1 回だけ出力します。色や別レイヤーの画像は含まれません。JavaScript と Python は `snapshot()`、Rust は `snapshot()?`、Go は `Snapshot()` で取得できます。

C は `tidal_snapshot(ctx, NULL, 0)` で必要なバイト数を確認し、同じフレームに対して出力先と容量を渡します。末尾の NUL は付きません。[C の例](../tests/smoke.c) と [ヘッダー](../include/tidal.h) を参照してください。1.2.0 で追加したこの関数と、2.0.0 で追加した `tidal_snapshot_svg` は、送信待ちの画像をセルに変換したプレビューを返します。書き出し後でも、元の画像を端末へ送れます。

`ui.snapshot.writeSvg(&grid, writer)` は文字とスタイルを 1 セル 10 × 20 ピクセルで出力します。画像レイヤーは含みません。端末と SVG のフォントにより字形は変わります。[出力例](projects.svg) は `zig build projects -- --svg 84 20` で作成できます。[7 言語の書き出し例](SNAPSHOTS.ja.md)には C の `tidal_snapshot_svg` と、画像を表示する前後の違いも載せています。

## 外部言語と ABI 1

[互換性試験](COMPATIBILITY.md)の `API` は C と Wasm で共通、`NATIVE_API` はネイティブ専用、`INLINE_API` はヘッダー内の関数です。[TextArea](TEXTAREA.md) は Wasm からも使えます。`tidal_textarea_state` のカーソル列はセル単位、選択範囲の両端は UTF-8 のバイト単位です。`tidal_textarea_text` は内容を保持したまま何度でも読み出せます。

候補リスト、表、テーマ、画像描画は Wasm からも使えます。端末の制御やワーカー通知はネイティブ専用です。[ヘッダー](../include/tidal.h)の端末 API を直接使う場合は、次の順で操作します。`tidal_app_open` で端末を開き、`tidal_app_next` から入力・定期更新・描画要求を受け取ります。描画要求には指定された大きさの画面で `tidal_app_present` を呼び、終了時にはエラー経路も含め `tidal_app_close` を 1 回呼びます。`tidal_pick` は単独で端末を使い、検索結果の元の位置に 1 を足した値を返します。[Rust](RUST.md) と [Go](GO.md) では 0 始まりに変換します。`tidal_app_open_ex` と `tidal_pick_ex` は制御端末とインライン表示を選べます。

[Dusk テーマ](DIFF.md#make-changes-stand-out)には `tidal_diff_draw_dusk` を使います。クリック位置を `tidal_diff_select_at` に渡すと、変更箇所のグラフや左右のペインから行を選択できます。[上下に伸びる棒グラフ](CHARTS.md)は `tidal_diverging_bars` で描き、`tidal_plot_at` でセルから元データの範囲、`tidal_plot_band` でデータの位置からセルの矩形を取得します。

`tidal_palette_*` で別名や複数語を検索し、`TIDAL_COMMAND_CHOSEN` と `TIDAL_COMMAND_DISABLED` を区別できます。`tidal_diff_*` で変更前後を比較し、画面が狭くなると選択中の行を保ったまま縦に並べます。C の選択位置とハンク番号は 1 始まり、0 は未選択です。`tidal_app_next_with_waker` と `tidal_waker_notify` を組み合わせると、フォーカスを失っていても [ワーカーの完了通知](WORKERS.md) を受け取れます。

差分内の文字列は `tidal_diff_find`、選択位置の復元は `tidal_diff_select_row`、検索の強調解除は `tidal_diff_clear_match` を使います。Cでは `tidal_diff_info.selected` と同じく1から数え、0は未選択です。Zig・Rust・Goは0から数えます。[Gitアプリの実例](GIT-REVIEW.md)と[検索の仕様](DIFF.md#jump-to-a-row-or-search-source-text)を参照してください。

C の関数名と値の意味は [tidal.h](../include/tidal.h) にまとめています。1.0.0 では `tidal_batch` と `tidal_set_mode` を追加しました。1.0.1 は画像用に `tidal_pixels_load_png` を追加しました。旧版も ABI 1 を返します。新しい関数を使う際は同じリリースの共有ライブラリとヘッダー、または同梱の Wasm を組み合わせてください。Zig の内部構造体を FFI に渡す必要はありません。

`tidal_render` は返す差分を生成した時点で描画状態を進めます。出力を捨てた場合は invalidate で全体を再送します。C の戻りバッファと Rust の render は借用、JS・Python・Go では所有するコピーです。画面を別スレッドで同時に更新しないでください。
