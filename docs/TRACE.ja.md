# 遅いフレームを探す

[English](TRACE.md) · [ガイド一覧](README.md) · [作例](../examples/timings.zig) · [計測データ](../examples/session.ms) · [不等間隔の記録](SCALES.ja.md)

セッション画面の再生中に、テキストの編集と PNG の読み込みを繰り返しました。この記録では最初のフレームに 209 ms かかり、その後も 6 回、30 fps の目安を超えています。**2** を押して 2 番目に遅いフレームを選び、**+** を 3 回押して前後を見てみましょう。

```sh
zig build timings
zig build timings -- --images=cells
zig build timings -- --range 120:140 --summary
```

![434 フレームの実測値。33.33 ms の線を超える 7 つのピークと、遅い順に並べたフレームが見える](timings.png)

横軸は**フレーム番号**です。縦軸は短い処理も読めるよう、ゼロを起点に log₂(1 + ミリ秒) で表示します。目盛りの単位はミリ秒です。`l` または右上の目盛り名をクリックすると線形表示に切り替わります。集計にはどちらも変換前の値を使います。

![57 列の端末で 114 から 168 番を表示。選択した 129 番は予算を 41.82 ms 超過している](timings-narrow.png)

Kitty で撮影しました。ピクセルで描くのはグラフの内側だけです。見出しや軸、集計は端末の文字のままです。幅が 88 列未満、または高さが 14 行未満になると、順位表を畳んでグラフを広げます。数字キーは引き続き使えます。操作できる最小サイズは 24 列 × 6 行です。セル表示では 1 文字を横 2 × 縦 4 の点に分け、予算を超える部分を太字で、モノクロ時の選択範囲を反転で示します。

## 区間を調べる

| 操作 | 入力 |
| --- | --- |
| 選択 | グラフ上をドラッグするか、← → で移動します。Shift を押しながら動かすと範囲が広がります。グラフ外でボタンを離しても端まで選べます。 |
| 大きく移動 | Home と End で両端へ、Page Up と Page Down で表示区間の約 10% ずつ移動します。 |
| 遅い箇所を探す | `[` `]` で予算を超えたフレームを順に巡ります。`1`～`9` または順位表のクリックで表示区間の遅いフレームに移動します。同値なら元の順です。 |
| 拡大と縮小 | 複数選んで `z` を押すと選択範囲が画面に収まります。`+` と `-` は選択の中心、ホイールはポインターの位置を基準にします。`0` で全体表示に戻ります。 |
| 解除 | `a` で選択を解除すると表示中の区間を集計します。Esc はドラッグの中止、選択の解除、全体表示、終了の順に 1 段階ずつ戻ります。 |
| 終了 | Enter で選択区間または表示区間の JSON を標準出力に返します。`q` なら何も出力しません。`?` は操作一覧です。 |

同梱データは Linux x64、Node.js 24 での 1 回の記録です。[セッションのベンチマーク](../bench/session.mjs)の各フレームの処理時間を計り、初回の処理と 32 フレームごとの PNG 読み込みを含めています。端末が実際に表示するまでの時間は含みません。Node.js 20 以降と Zig 0.14.1 を使い、リポジトリのルートから自分の環境でも計測できます。

```sh
zig build apps -Doptimize=ReleaseSafe
node bench/session.mjs --seconds 15 --timings > frames.ms
zig-out/bin/timings --budget 16.67 frames.ms
printf '2\n-\n5\n11\n' | zig-out/bin/timings --range 2:4 --budget 5 -
cat frames.ms | zig-out/bin/timings --tty - > selection.json
```

標準入力か標準出力がパイプのとき、既定では JSON を 1 件返します。`--tty` で操作画面を制御端末に分けられます。入力を最後まで読んでから画面を開きます。`--snapshot` はテキスト、`--svg` はセル表示をもとにしたベクター画像です。どちらも `--width` と `--height` でサイズを指定できます。

- 1 行につき 0 ～ 86,400,000 ミリ秒の値を 1 つ書きます。欠測は `-` の 1 行で位置を残します。空行と、前後の空白を除いた後に `#` で始まる行には番号を振りません。上限は 16 MiB、1,048,576 フレームです。値は 32 ビット浮動小数点数で保存します。
- **CLI は 1 始まりで両端を含みます。** 上の 4 行の例で 2 ～ 4 番を選ぶと、実測 2 件、欠測 1 件、平均 8 ms、95 パーセンタイル 11 ms、予算超過 1 件です。`peak` は最大値が最初に現れた元のフレーム番号です。すべて欠測のとき、統計値と `peak` は null になります。
- p95 は有限の値を小さい順に並べたとき、件数の 95% を切り上げた順位の実測値です。ドラッグ中は集計を簡略化し、ボタンを離した時点で確定します。拡大時は表示区間と重なる選択だけを残します。

## 自分のアプリで範囲を選択する

独立した時系列ごとに `Brush` を 1 つ保持します。入力は等間隔の測定値です。時刻が不規則なデータは先に等間隔へ変換するか、[ラスター描画](RASTER.md)で座標を指定します。NaN と無限大は位置を保ったまま線を切ります。密な区間では連続する値の最小と最大を残すため、遅いフレームが 1 件だけでも見落としにくくなります。

リポジトリのルートに `trace.zig` として保存し、`zig test --dep tidal -Mroot=trace.zig -Mtidal=src/root.zig` で実行できます。

```zig
const std = @import("std");
const ui = @import("tidal");

test "a missing frame keeps its place when selecting a spike" {
    var grid = try ui.Grid.init(std.testing.allocator, 36, 6);
    defer grid.deinit();
    const ms = [_]f32{ 1, std.math.nan(f32), 72, 3, 1 };
    var brush = ui.trace.Brush{};
    const plot = brush.draw(grid.canvas(), &ms, .{});

    const active = plot.band(2).?;
    const press = ui.input.Mouse{
        .kind = .press, .button = .left, .x = active.x, .y = active.y,
    };
    try std.testing.expect(brush.handle(.{ .mouse = press }) == .preview);
    var release = press;
    release.kind = .release;
    try std.testing.expect(brush.handle(.{ .mouse = release }) == .changed);
    _ = brush.handle(.{ .key = .{ .code = .left, .mods = .{ .shift = true } } });
    const range = brush.range().?;
    const selected = ms[range.first..range.end];
    const stats = ui.trace.Stats.init(selected);
    try std.testing.expect(stats.missing == 1 and stats.count == 1);
    try std.testing.expect(range.first + stats.max_index == 2);
    try std.testing.expect(ui.trace.Stats.percentile(selected, 95).? == 72);
}
```

- **API は 0 始まりで終端を含みません。** `plot.at(x, y)` はセルの絶対座標から元データの区間を返します。1 回のクリックで複数のフレームを選ぶこともあります。`plot.dotAt` は点の絶対座標を使います。ピクセル座標を取得できる場合、`brush.handle` はセルの左右を区別します。
- ドラッグ中に領域の外へ出たときも、ポインターとフォーカスのイベントを `brush.handle` に渡します。フォーカスを失うか領域の大きさが変わると、ドラッグ前の選択に戻ります。`.preview` は仮の選択、`.changed` は確定です。入力元を変えたら選択を消します。拡大したときは範囲の基準を変えます。[操作の実装](../examples/timing_view.zig)では右から左に選んだときも操作中の端を保ちます。
- 独自のグラフでは `brush.sync(plot)` と `plot.raster(area)` を使います。`frame.measureImage` で実際の画像寸法を取得し、RGB の描画面に描いて `frame.image` で配置します。`raster.point(i, value)` は注釈を置くピクセル中心の絶対座標を返します。[描画の実装](../examples/timing_paint.zig)は両方の表示で選択を共有します。
- [Stats](../src/trace_stats.zig) は補償和を使った 64 ビットの平均、最大と最小、最初に現れる位置を求めます。取り出す前に `count` を確認します。パーセンタイルには最大 5 回の走査と 256 個のカウンターを使います。どちらも動的確保や入力の並べ替えはありません。統計ヘルパーは現在 Zig 用です。

## Zig で基準線を重ねる

毎フレーム、最初の系列を `draw` で描き、同じキャンバスと明示した値域で `overlay` を呼びます。標本数をそろえると同じ番号の点が横方向にそろいます。上の例に次のテストを追加してみましょう。

```zig
test "compare frame times with a 16 ms budget" {
    var grid = try ui.Grid.init(std.testing.allocator, 36, 6);
    defer grid.deinit();
    const c = grid.canvas();
    const scale = ui.trace.Extent{ .min = 0, .max = 32 };
    _ = ui.trace.draw(c, &.{ 8, 24, 12, 10 }, .{
        .extent = scale, .highlight = .{ .first = 1, .end = 2 },
    });
    _ = ui.trace.overlay(c, &.{ 16, 16, 16, 16 }, .{
        .extent = scale, .fg = 0xffbf69, .attrs = .{ .bold = true },
    });
}
```

戻り値の `Plot` は系列ごとに独立しています。欠測部分では下の線が見えます。同じセルの点字の点はすべて残り、前景色は最後に描いた線の色になります。背景色や、選択範囲の反転などの属性も残ります。この例ではモノクロでも 16 ms の目安を太字で示します。正確に比較するには数値も併記しましょう。

ラベルは最後に描きます。線が文字に重なると文字は置き換わります。全角文字の片側に線が触れると、もう片側は描画領域の外でも背景色を保ったまま空白になります。

## 言語別の実装

各リンクは[セル](../tests/trace_parity.py)と[ピクセル](../tests/image_parity.py)の比較テストで実行するコードです。ピクセル描画は任意です。セルのグラフに画像を重ねるときは、ピクセル寸法に加えて表示列数も指定すると、目印と選択位置が揃います。

| 言語 | セルと範囲選択 | RGB 表示 |
| --- | --- | --- |
| Zig | [`ui.trace.Brush`](../tests/trace_parity/main.zig) | [`ui.trace.Raster`](../tests/image_parity/main.zig) |
| C / C++ | [`tidal_trace_draw`](../tests/trace_parity/main.c) | [`tidal_pixels_trace`](../tests/image_parity/main.c) |
| Rust | [`trace` + `Brush`](../tests/trace_parity/main.rs) | [`PixelCanvas::trace`](../tests/image_parity/main.rs) |
| Go | [`Trace` + `Brush`](../tests/trace_parity/main.go) | [`PixelSurface.Trace`](../tests/image_parity/main.go) |
| Python | [`Tidal.trace` + `Brush`](../tests/trace_parity.py) | [`PixelSurface.trace`](../tests/image_parity.py) |
| JavaScript / TypeScript | [`ui.trace` + `Brush`](../tests/trace_parity/main.mts) | [`PixelSurface.trace`](../tests/image_parity/trace.mts) |
