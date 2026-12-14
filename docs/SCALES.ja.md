# 不等間隔の観測値を描く

[English](SCALES.md) · [等間隔の波形](TRACE.ja.md) · [画像ペイン](PANES.ja.md) · [Zig の実装](../src/scale.zig)

測定開始から 0 秒、1 秒、10 秒、100 秒の記録を 600 ピクセルの幅に置くと、横の位置は **0、6、60、600** です。横軸の線形スケールには経過時間と描画範囲を渡します。応答時間が数桁にわたる場合は縦を対数軸にできます。

[Plot](PLOT.ja.md) を起動すると拡大、範囲選択、元の行の書き出しを試せます。下の画像は同じグラフを点字で描いたものです。

[![点字で3本の曲線を描いた端末画面](plot-cells.png)](PLOT.ja.md)

## Zig で散布図を描く

次の Zig の散布図は 1 セルあたり横 2 点、縦 4 点の点字を使います。縦の範囲を下から上へ指定すると、大きな値が上に来ます。0 は対数軸に置けないので 4 件のうち 3 件を描きます。

```zig
const std = @import("std");
const ui = @import("tidal");

test "irregular samples in a Braille plot" {
    var grid = try ui.Grid.init(std.testing.allocator, 51, 6);
    defer grid.deinit();
    const dots = ui.graphics.Pixels.braille(grid.canvas());
    const time = ui.Scale.init(.linear, 0, 100, 0, @floatFromInt(dots.width() - 1)).?;
    const latency = ui.Scale.init(.log, 1, 1000, @floatFromInt(dots.height() - 1), 0).?;
    const samples = [_][2]f64{ .{ 0, 5 }, .{ 1, 40 }, .{ 10, 0 }, .{ 100, 800 } };
    var count: usize = 0;
    for (samples) |sample| {
        const x = time.project(sample[0]) orelse continue;
        const y = latency.project(sample[1]) orelse continue;
        dots.plot(@intFromFloat(@round(x)), @intFromFloat(@round(y)), 0xffc447);
        count += 1;
    }
    try std.testing.expectEqual(3, count);
    try std.testing.expectEqual(@as(f64, 100), time.invert(101).?);
    var labels: [4]f64 = undefined;
    try std.testing.expectEqualSlices(f64, &.{ 1, 10, 100, 1000 }, latency.ticks(&labels));
    const reading = ui.Scale.Label.fit(3.302, 5).?;
    try std.testing.expectEqualStrings("3.302", reading.text());
    try std.testing.expect(!reading.rounded);
}

test "retain column extrema, lift at gaps, pick a hidden sample" {
    var grid = try ui.Grid.init(std.testing.allocator, 32, 6);
    defer grid.deinit();
    const dots = ui.graphics.Pixels.braille(grid.canvas());
    const index = ui.Series.init(&.{ 0, 1, 2, 3, 4, 5, 100, 1000 }).?;
    const ys = [_]f64{ 2, 9, 4, std.math.nan(f64), 1, 8, 6, 2 };
    const x = ui.Scale.init(.linear, 0, 1000, 0, 63).?;
    const y = ui.Scale.init(.linear, 1, 9, 23, 0).?;
    var path = index.points(&ys, x, y).?;
    var prev: ?ui.Series.Point = null;
    var count: usize = 0;
    while (path.next()) |p| : (count += 1) {
        const col: i32 = @intFromFloat(@round(p.x));
        const row: i32 = @intFromFloat(@round(p.y));
        if (p.move) {
            dots.plot(col, row, 0x99ddff);
        } else {
            dots.line(@intFromFloat(@round(prev.?.x)), @intFromFloat(@round(prev.?.y)), col, row, 0x99ddff);
        }
        prev = p;
    }
    try std.testing.expectEqual(6, count);
    try std.testing.expectEqual(2, index.nearest(x, x.project(2).?).?);
}
```

`project` は値を描画位置に、`invert` は描画位置を値に変換します。単位をそろえてください。点字グラフ内でクリックしたセルの水平中心は、左端からの列番号を使って `2 * column + 0.5` になります。RGB 描画なら[画像内の座標](PANES.ja.md)に変換してから使います。

## 読み取りと目盛り

Zig の [`Scale.Label.fit(value, columns)`](../src/scale_label.zig) は最大 24 バイトの ASCII ラベルを返します。`text()` はラベル内のデータを参照します。元の数に戻せる十進表記や指数表記を優先し、桁を丸めた場合は `rounded` が立ちます。24 列あれば、すべての有限な `f64` の値が符号込みで収まります。ゼロは符号を区別しません。非有限値や幅不足には `null` を返します。[Plot](../examples/plot_paint.zig) では縦軸の幅を値に応じて広げ、丸めて同じ表記になる目盛りや、隣と重なるラベルを省きます。

- データの範囲と画面上の範囲には、それぞれ異なる有限の端点を指定します。どちらも降順を使えます。対数軸ではデータ側を正の範囲にします。リサイズや拡大のたびに描画範囲を更新し、幅が 1 ピクセル以下なら描画を省くか数値だけを示します。
- 範囲外の値や非有限値には対応する位置がありません。[言語ごとの一括変換](SCALES.md#pick-a-scale)では、最大 1,048,576 個の入力を同じ長さのまま変換し、無効な位置に `NaN` を残します。選択中の行番号と結果がずれません。欠測箇所では線を途切れさせ、画面の外をまたぐ連続した線は端で切ってから変換します。
- `ticks` には置けるラベル数を渡します。最大 256 個、重複のない値がデータ側の軸の順で返ります。1 枠なら始点だけ、2 枠以上で適切な刻みが足りなければ両端を返します。時刻や単位を付けてから、実際に表示する幅を確認します。
- 端末では複数の観測値が同じ列に丸められることがあります。`invert` で近い観測点を探し、読み取り欄には元の値を表示してください。

[共通テスト](../tests/scale_parity.py) で時刻の位置、欠測、対数軸の目盛り、逆変換を全言語で比較しています。

## 表示用の頂点と元の行を分ける

第2のテストでは、先頭6点の横座標を整数に丸めるとすべて0になります。`points` は列ごとに最初・最小・最大・最後の観測値を重複なく、入力順で返します。ここで残る行の添字は **0、1、4、5、6、7** です。行3の欠測の直後は `move` が真になるので、点1から点4をつなぎません。1列の短い区間が丸ごと省略されることもあります。集計や出力には元のデータを使います。

- x は有限の昇順で同じ値を許します。Zig の `Series.init` は検査したスライスを借用します。値を固定しておけば `nearest` は O(log n) で、`points` は追加のヒープ領域を使いません。C と各バインディングは呼び出しごとに入力を検査し、最大 1,048,576 行を受け取ります。
- `nearest` は表示範囲内で投影後の距離を比較します。同距離では最も小さい添字を返します。y が欠測でも、その行の時刻を確認できます。`points` の先頭と、欠測や y の範囲外をまたぐ箇所は新しい線の始まりです。
- 実装例は [描画のキャッシュ](../examples/plot_graph.zig) と [8クライアントの比較](../tests/scale_parity) にあります。

| 言語 | 表示用の頂点 | 元の行 |
| --- | --- | --- |
| Zig | `index.points(ys, x, y)` | `index.nearest(x, position)` |
| C | `tidal_series_points(&x, &y, xs, ys, n, out, capacity)` | `tidal_series_nearest(&x, xs, n, position)` |
| Rust | `x.points(&y, &xs, &ys)?` | `x.nearest(&xs, position)?` |
| Go | `x.Points(y, xs, ys)` | `x.Nearest(xs, position)` |
| Python | `x.points(y, xs, ys)` | `x.nearest(xs, position)` |
| JS / TS | `x.points(y, xs, ys)` | `x.nearest(xs, position)` |
