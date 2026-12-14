# ゲージと凡例の色をそろえる

[English](PAINTS.md) · [パス](VECTOR.ja.md) · [当たり判定](VECTOR-QUERIES.ja.md) · [グラデーションの API](../src/gradient.zig)

複数の図形で同じ色に同じ意味を持たせたいときは、1つの `ui.Gradient` を共有します。ここでは半円の頂点と凡例の中央が同じ緑になります。凡例を左右に分けて描き、一部分だけを描き直しても色の位置がずれないことをテストします。

リポジトリのルートに `paints.zig` として保存し、Zig 0.14.1 で実行してください。

```zig
const std = @import("std");
const ui = @import("tidal");

test "the gauge and legend share one scale" {
    var rgb: [41 * 28 * 3]u8 = undefined;
    const surface = try ui.raster.Surface.init(41, 28, &rgb);
    const c = surface.canvas();
    c.clear(0x101820);

    const paint = try ui.Gradient.init(.linear, .pad, .{ .x = 8.5, .y = 0 }, .{ .x = 32.5, .y = 0 }, &.{
        .{ .offset = 0, .color = 0x38bdf8 },
        .{ .offset = 0.5, .color = 0x4ade80 },
        .{ .offset = 1, .color = 0xfbbf24 },
    });
    const bar = ui.raster.Rect{ .x = 6, .y = 21, .w = 29, .h = 5 };
    c.clip(.{ .x = 0, .y = 0, .w = 20, .h = 28 }).paintRect(bar, 2, &paint, 255);
    c.clip(.{ .x = 20, .y = 0, .w = 21, .h = 28 }).paintRect(bar, 2, &paint, 255);

    var storage: [64]ui.vector.Vertex = undefined;
    var path = ui.vector.Path.init(&storage);
    try path.arc(0, 0, 12, 12, std.math.pi, std.math.pi);
    const stroke = ui.vector.Stroke{
        .transform = (ui.vector.Transform{}).translated(20.5, 16.5),
        .width = 4,
        .gradient = &paint,
    };
    try path.stroke(c, stroke);

    const image = surface.image();
    try std.testing.expectEqual(0x4ade80, image.pixel(20, 4));
    for (8..33) |x| {
        const cx = @as(f32, @floatFromInt(x)) + 0.5;
        try std.testing.expectEqual(paint.sample(cx, 23.5).color, image.pixel(x, 23));
    }
    try std.testing.expect(try path.containsStroke(20.5, 4.5, stroke));
    try std.testing.expect(!try path.containsStroke(20.5, 16.5, stroke));
}
```

```sh
zig test -j1 --dep tidal -Mroot=paints.zig -Mtidal=src/root.zig
```

## サーフェス上で色の位置を決める

パスを変換しても、描画範囲をクリップしても、グラデーションの位置はサーフェス上で固定されます。パスに合わせて色も平行移動する場合は、両端の座標も同じだけずらします。`Fill` や `Stroke` に `.gradient = &paint` を指定すると単色の設定より優先されます。角丸の矩形には `paintRect` を使います。手軽な `Canvas.gradient` は上下2色の sRGB 値をチャネルごとに補間します。

`sample(x, y)` は指定した点の色とアルファ値を返します。ピクセル `(20, 4)` では中心の `(20.5, 4.5)` を使います。保存された RGB と直接比較できるのは、不透明な図形がピクセル全体を覆う場合です。

| 種類 | 2点の指定方法 |
| --- | --- |
| `.linear` | 軸の始点と終点を指定します。軸に投影した位置を始点からの割合で表します。 |
| `.radial` | 中心と円周上の1点を指定します。中心から半径の半分の位置が 0.5 です。 |
| `.sweep` | 中心と基準の半直線上の1点を指定します。時計回りの1周を 1 とし、中心では 0 を使います。 |

`.pad` は値を 0〜1 に収めます。`.repeat` は周期 1 で繰り返すので、−0.25 は 0.75、1 は 0 になります。`.reflect` は 1 ごとに折り返すので、1.25 は 0.75 になります。円周や繰り返しの継ぎ目を目立たなくするには、0 と 1 の色とアルファ値をそろえます。色をくっきり切り替えるには同じ位置に複数の色を指定します。その位置では最後の色が優先されます。

## 色と不透明度を選ぶ

`Gradient.init` は 2〜16 個のカラーストップをコピーします。位置は 0〜1 の範囲で小さい順に並べ、色は `0xRRGGBB` で指定します。条件を外れると `InvalidStops` になります。最初と最後のストップの外側では近い側の色を保ちます。軸の2点は `f32` で異なる必要があり、座標は ±1,048,576 以内の有限値に限ります。違反すると `InvalidAxis` になります。

アルファ値は 0〜255 の範囲で線形補間し、色はアルファ値で重み付けして OKLab で補間します。そのため、透明な黒へフェードさせても元の色相を保てます。描画時にサンプルのアルファ値、描画全体の不透明度、ピクセルの被覆率を掛け合わせ、sRGB のバイト値で不透明な RGB24 に合成します。

ポインタを使う間はグラデーションを保持してください。サーフェスは RGB バッファを、パスは頂点配列を借ります。使用中はどちらも移動させず、未初期化のサーフェスは合成前に `clear` で塗りつぶします。

## 円弧と当たり判定を決める

`arc(cx, cy, rx, ry, start, sweep)` には正の半径とラジアン単位の角度を渡します。右向きが 0 で、回転角は正なら時計回り、負なら反時計回りに最大1周です。1周すると始点に正確に戻ります。空のパスや `close()` の直後なら新しい輪郭が始まります。開いた輪郭の末端と円弧の始点が離れていると、回転角が 0 でも直線でつながります。

ゲージは開いたまま描きます。閉じると弦が加わります。塗りでは輪郭が自動的に閉じるので、扇形にするときは円弧の後に `lineTo(cx, cy)` で中心まで線を引きます。半透明の線をつなぐときは1回の `stroke` でまとめて描くと重なった部分の合成が1回で済みます。

`path.tolerance` は円弧を追加する前に設定します。既定の許容誤差はパスの座標系で 0.2 です。小さくすると、必要な頂点数が増えることがあります。上限はバッファの長さと 1,024 の小さい方です。`PathFull` になると円弧を追加する前の状態に戻ります。

線の判定には `containsStroke`、塗りの判定には `contains` を使い、描画時と同じスタイルとサーフェス上の座標を渡します。拡大縮小しても線幅のピクセル数は一定です。判定にはクリップ、アルファ値、アンチエイリアスが影響しません。クリップ範囲外の点は別途除外してください。

## 他の SDK での呼び出し方

リンク先のテストでは各言語で同じ場面を描き、ピクセル単位で比較します。バインディングとピクセルライブラリのバージョンをそろえてください。各 SDK での解放方法は [パスの所有権](VECTOR.ja.md#ほかの言語で同じ形を扱う) を参照してください。

| 言語 | 作成と色の取得 | 描画 | 円弧 |
| --- | --- | --- | --- |
| [C](../tests/image_parity/main.c) | `tidal_gradient`, `tidal_pixels_sample_gradient` | `tidal_pixels_paint_rect`, `tidal_pixels_fill_gradient`, `tidal_pixels_stroke_gradient` | `TIDAL_PATH_ARC` |
| [Rust](../tests/image_parity/main.rs) | `Gradient::new`, `sample` | `paint_rect`, `fill_gradient`, `stroke_gradient` | `PathCommand::arc` |
| [Go](../tests/image_parity/main.go) | `NewGradient`, `Sample` | `PaintRect`, `FillGradient`, `StrokeGradient` | `Arc` |
| [Python](../tests/image_parity.py) | `Gradient`, `sample` | `paint_rect`, `fill_gradient`, `stroke_gradient` | `PathCommand.arc` |
| [JS と TS](../tests/image_parity/gradient.mts) | `new Gradient`, `sampleGradient` | `paintRect`, `fillPath`, `strokePath` に `{ gradient }` を指定 | `["arc", cx, cy, rx, ry, start, sweep]` |

`tidal-kit/pixels` の `opacity` は 0〜1 で指定します。パスは作成元のサーフェスで使い、使い終えたら `destroy()` を呼びます。
