# API ガイド

[全体の設計](ARCHITECTURE.md) · [文字とピクセルの同時利用](HYBRID.md) · [外部 API](PIXELS.md)

[導入とテスト](ADOPTION.md) · [移行](MIGRATION.md) · [独自ビュー](TREE.md) · [画像付き履歴](CAPTURES.md)

## どの層から使うか

| 目的 | Zig | JavaScript / TypeScript | Python / C |
| --- | --- | --- | --- |
| 入力と画面をまとめて管理 | ui.run | runApp | 端末はホスト管理 |
| 描画だけ組み込み | Renderer.present | Tidal.render | Tidal.render / tidal_render |
| 入力だけデコード | input.Parser | runApp の onEvent | Decoder / tidal_parser_step |
| レイアウト | layout.split, gridViews, Wrap | row, column, box, grid, stack | 座標を指定 |
| 文字幅 | ui.width | ui.measure | ui.measure / tidal_width |
| セル上の図形 | graphics.Pixels | ui.line, fill | line, fill |
| RGB 画像 | raster.Surface、vector.Path、typeface | PixelSurface | C の tidal_pixels_ctx |
| [PNG と添付画像](ATTACHMENTS.md) | ui.png.decode、Presenter | PixelSurface.loadPNG、ImageDeck | C の tidal_pixels_load_png |
| [履歴・検索・差分](SESSION.md) | richtext、editor | Transcript、SessionView、MarkdownStream、LineEditor | ホスト側で構成 |
| 端末の表示切り替え | ui.hybrid.run | ホストが選択 | ホストが選択 |

Zig が最も広い API を持ちます。外部言語の ABI 1 は単行文字、塗り、角丸パネル、点字の線、進捗バー、一括描画、色モード、差分出力、入力デコードを公開します。Zig の全ウィジェットを外部言語へ移植した段階ではありません。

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

ui.run の model は event と draw を公開します。event の戻り値は ignore、redraw、quit です。Ctrl+C は既定でループが処理します。モデル側が受け取る場合は quit_on_ctrl_c を false にします。fps は既定 0 で、入力がなくサイズが変わらなければ描画しません。入力に伴う描画は `max_redraw_fps` でまとめられます。Node では `maxRedrawFps` を指定します。fps を指定しても animating() が false なら連続描画を止められます。Frame.last に前回の bytes、compared、glyphs、moves が入ります。

input.Event は key、mouse、focus、paste_begin、paste_byte、paste_end に分かれます。interaction.Focus は Tab と Shift+Tab の循環、interaction.Paste はバッファの上限を超えた貼り付け全体の拒否に利用できます。貼り付けが大きくてもメモリは固定です。独自ループで Parser.feed を呼んだ後は drain が null を返すまで読み出し、未完の Escape は短い無入力時間を置いて timeout で確定します。

## 複数の部品を組み合わせる

- `layout.gridViews` は列と行の Track をそれぞれ指定します。`layout.Wrap.next` は要求した矩形を横に並べ、収まらなければ次の行へ移ります。
- [Scene](SCENE.md) を使うと、小さな部品ごとにIDを登録し、Tab移動、マウスキャプチャ、親へのイベント伝播、モーダル内のフォーカス管理をまとめられます。
- [richtext と virtual](RICHTEXT.md) はストリームの断片、Markdown、構文強調、表示範囲だけを作るリスト、上限付きのログに対応します。
- [editor.Editor](EDITOR.md) が複数行、widgets.Editor が単行の入力を担当します。[image.Image](IMAGES.md) は RGB の画素配列を受け取ります。

## 画面を取得する

`ui.snapshot.write(&grid, writer)` と `ui.snapshot.length(&grid)` は差分を確定せず、行末の空白を残し、行と行の間だけに LF を入れます。幅 2 の文字は 1 回だけ出力します。色や別レイヤーの画像は含まれません。JavaScript と Python は `snapshot()`、Rust は `snapshot()?`、Go は `Snapshot()` で取得できます。

C は `tidal_snapshot(ctx, NULL, 0)` で必要なバイト数を確認し、同じフレームに対して出力先と容量を渡します。末尾の NUL は付きません。[C の例](../tests/smoke.c) と [ヘッダー](../include/tidal.h) を参照してください。1.2.0 の新しい関数は `tidal_snapshot` と `tidal_pixels_load_png_status` です。

## 外部言語と ABI 1

C の関数名と値の意味は [tidal.h](../include/tidal.h) にまとめています。1.0.0 では `tidal_batch` と `tidal_set_mode` を追加しました。1.0.1 は画像用に `tidal_pixels_load_png` を追加しました。旧版も ABI 1 を返します。新しい関数を使う際は同じリリースの共有ライブラリとヘッダー、または同梱の Wasm を組み合わせてください。Zig の内部構造体を FFI に渡す必要はありません。

`tidal_render` は返す差分を生成した時点で描画状態を進めます。出力を捨てた場合は invalidate で全体を再送します。C の戻りバッファと Rust の render は借用、JS・Python・Go では所有するコピーです。画面を別スレッドで同時に更新しないでください。
